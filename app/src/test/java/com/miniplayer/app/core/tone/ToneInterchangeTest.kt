package com.miniplayer.app.core.tone

import java.io.File
import java.nio.file.Files
import java.util.Base64
import java.util.UUID
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

class ToneInterchangeTest {
    private lateinit var tempDir: File
    private lateinit var store: TonePresetStore
    private val json = Json { ignoreUnknownKeys = true }

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("tone_interchange_test_").toFile()
        store = TonePresetStore(
            file = File(tempDir, "store.json"),
            cacheRootDir = File(tempDir, "cache"),
        )
    }

    @After
    fun tearDown() {
        tempDir.deleteRecursively()
    }

    @Test
    fun purePresetExportAndFourTierAssetResolutionRoundTrip() {
        // 1. Export built-in preset (strictly tone-only, zero song timestamps)
        val jrock = TonePackCatalog.builtInPreset(TonePackCatalog.PRESET_JROCK_ID)!!
        val exportedBytes = ToneInterchange.exportPresetsJson(listOf(jrock), store)
        val exportedStr = exportedBytes.toString(Charsets.UTF_8)
        assertEquals(PlayTonePresetDocument.SCHEMA_V1, ToneInterchange.detectSchema(exportedBytes))
        assertFalse(exportedStr.contains("start_ms"))
        assertFalse(exportedStr.contains("section_hint"))

        // Amendment A6: exported_at must be ISO-8601 WITHOUT fractional seconds and preset id valid UUID
        val rootObj = json.parseToJsonElement(exportedStr) as JsonObject
        val exportedAt = (rootObj["exported_at"] as JsonPrimitive).content
        assertTrue(
            "exported_at must be ISO-8601 UTC without fractional seconds, got: $exportedAt",
            ISO8601_NO_FRACTION_REGEX.matches(exportedAt),
        )
        val presetIdStr = (((rootObj["presets"] as JsonArray)[0] as JsonObject)["id"] as JsonPrimitive).content
        assertNotNull(UUID.fromString(presetIdStr))

        // 2. Import external matcher .playtone resolving built-in assets by file_name only (Tier 2a)
        val externalJson = """
            {
              "schema": "miniplayer.tone.preset.v1",
              "source_app": "tone-matcher-py/1.0",
              "presets": [
                {
                  "name": "Matched JCM800 Lead",
                  "category": "jrock",
                  "chain": {
                    "drive": {
                      "enabled": true,
                      "mode": "pedal_nam",
                      "pedal_asset": { "file_name": "pedal_sd1_boost.nam" }
                    },
                    "amp": {
                      "enabled": true,
                      "input_trim_db": 2.5,
                      "asset": { "file_name": "amp_jcm800_crunch.nam" }
                    },
                    "cab": {
                      "enabled": true,
                      "hpf_hz": 110,
                      "lpf_hz": 7500,
                      "asset": { "file_name": "ir_marsh_4x12_greenback.wav" }
                    }
                  }
                }
              ]
            }
        """.trimIndent().toByteArray()

        val initialSelected = store.selectedPresetId
        val report = ToneInterchange.importPresetsJson(externalJson, store)
        assertEquals(1, report.importedPresets.size)
        // Import must not clobber selectedPresetId
        assertEquals(initialSelected, store.selectedPresetId)
        val imported = report.importedPresets[0]
        assertEquals("builtin.amp.jcm800_crunch", imported.ampNamAssetId)
        assertEquals("builtin.pedal.sd1_boost", imported.pedalNamAssetId)
        assertEquals("builtin.ir.marsh_greenback", imported.cabIrAssetId)

        // 3. Embedded custom asset round-trip (Tier 3) + SHA-256 export
        val validNamBytes = """{"architecture":"Linear","config":{"receptive_field":1},"weights":[1.0]}""".toByteArray()
        val validWavBytes = byteArrayOf(
            'R'.code.toByte(), 'I'.code.toByte(), 'F'.code.toByte(), 'F'.code.toByte(),
            36, 0, 0, 0,
            'W'.code.toByte(), 'A'.code.toByte(), 'V'.code.toByte(), 'E'.code.toByte(),
            0, 0, 0, 0,
        )
        val customAmp = store.saveAssetData(validNamBytes, "custom_head.nam", "Custom Head", "Me", ToneAssetKind.AMP, "NAM")
        val customIr = store.saveAssetData(validWavBytes, "custom_cab.wav", "Custom Cab", "Me", ToneAssetKind.IR, "IR WAV")
        val customPreset = store.duplicatePreset(jrock, "Portable Rig").copy(
            ampNamAssetId = customAmp.id,
            cabIrAssetId = customIr.id,
        )
        store.savePreset(customPreset)

        val portableBytes = ToneInterchange.exportPresetsJson(listOf(customPreset), store, embedCustomAssets = true)
        val freshDir = Files.createTempDirectory("tone_interchange_fresh_").toFile()
        try {
            val freshStore = TonePresetStore(File(freshDir, "store.json"), File(freshDir, "cache"))
            val portableReport = ToneInterchange.importPresetsJson(portableBytes, freshStore)
            assertEquals(1, portableReport.importedPresets.size)
            assertEquals(2, portableReport.importedAssetsCount)
            val reimported = portableReport.importedPresets.single()
            assertNotNull(reimported.ampNamAssetId?.let { freshStore.asset(it) })
            assertNotNull(reimported.cabIrAssetId?.let { freshStore.asset(it) })
        } finally {
            freshDir.deleteRecursively()
        }
    }

    @Test
    fun atomicValidationRejectsBadEmbeddedAssetsWithoutLeavingOrphanedFiles() {
        val validNamB64 = Base64.getEncoder().encodeToString(
            """{"architecture":"Linear","config":{},"weights":[1.0]}""".toByteArray(),
        )
        val badWavB64 = Base64.getEncoder().encodeToString("NOT_A_WAV_FILE_AT_ALL".toByteArray())

        // First embedded asset is valid, second has invalid WAV header -> atomic reject leaves 0 files written!
        val payload = """
            {
              "schema": "miniplayer.tone.preset.v1",
              "presets": [{ "name": "Broken Bundle", "chain": {} }],
              "embedded_assets": [
                { "asset_id": "a1", "file_name": "ok.nam", "kind": "amp", "data_base64": "$validNamB64" },
                { "asset_id": "a2", "file_name": "bad.wav", "kind": "ir", "data_base64": "$badWavB64" }
              ]
            }
        """.trimIndent().toByteArray()

        try {
            ToneInterchange.importPresetsJson(payload, store)
            fail("Expected InvalidEmbeddedAsset")
        } catch (_: ToneInterchangeException.InvalidEmbeddedAsset) {
            // Expected
        }
        assertEquals("Atomic reject must leave 0 custom assets", 0, store.customAssets.size)
        assertEquals("Atomic reject must leave 0 bytes in cache", 0L, store.cacheSizeBytes())

        // Unsupported schema rejected
        try {
            ToneInterchange.importPresetsJson("""{"schema":"unknown.v9","presets":[]}""".toByteArray(), store)
            fail("Expected UnsupportedSchema")
        } catch (_: ToneInterchangeException.UnsupportedSchema) {
            // Expected
        }
    }

    @Test
    fun arrangementExportEnforcesIso8601NoFractionalSecondsAndValidUuids_AmendmentA6() {
        val arr = SongToneArrangement(
            trackId = "101",
            trackTitle = "迷星叫",
            trackArtist = "MyGO!!!!!",
            bpm = 190.0,
            defaultPresetId = TonePackCatalog.PRESET_JROCK_CLEAN_ID,
            defaultPresetName = "J-Rock Clean",
            autoSwitchEnabled = true,
            sections = listOf(
                SongToneSection(
                    id = UUID.randomUUID().toString().uppercase(),
                    label = "Intro",
                    startMs = 0L,
                    endMs = 12_000L,
                    presetId = TonePackCatalog.PRESET_JROCK_ID,
                    presetName = "J-Rock Rhythm",
                    levelOffsetDb = 1.0f,
                    pan = -0.2f,
                ),
                SongToneSection(
                    id = UUID.randomUUID().toString().uppercase(),
                    label = "Solo",
                    startMs = 12_000L,
                    endMs = 35_000L,
                    presetId = TonePackCatalog.PRESET_JROCK_SOLO_ID,
                    presetName = "J-Rock Solo",
                    muteTail = true,
                ),
            ),
            // Intentionally include non-zero milliseconds (987ms) to verify truncation/no-fraction!
            updatedAtEpochMs = 1_766_059_296_987L,
        )

        val exportedBytes = ToneInterchange.exportArrangementsJson(listOf(arr))
        val exportedStr = exportedBytes.toString(Charsets.UTF_8)
        assertEquals(PlayToneArrangementDocument.SCHEMA_V1, ToneInterchange.detectSchema(exportedBytes))

        val root = json.parseToJsonElement(exportedStr) as JsonObject
        val exportedAt = (root["exported_at"] as JsonPrimitive).content
        assertTrue(
            "A6: exported_at must have ZERO fractional seconds, got: $exportedAt",
            ISO8601_NO_FRACTION_REGEX.matches(exportedAt),
        )
        assertFalse("A6: exported_at must not contain '.'", exportedAt.contains('.'))

        val arrObj = (root["arrangements"] as JsonArray)[0] as JsonObject
        val updatedAt = (arrObj["updated_at"] as JsonPrimitive).content
        assertTrue(
            "A6: updated_at must have ZERO fractional seconds (iOS .iso8601 compat), got: $updatedAt",
            ISO8601_NO_FRACTION_REGEX.matches(updatedAt),
        )
        assertFalse("A6: updated_at must not contain '.'", updatedAt.contains('.'))

        // Verify ALL UUID fields parse cleanly as RFC-4122 UUIDs
        assertNotNull(UUID.fromString((arrObj["id"] as JsonPrimitive).content))
        assertNotNull(UUID.fromString((arrObj["default_preset_id"] as JsonPrimitive).content))
        val secs = arrObj["sections"] as JsonArray
        for (secEl in secs) {
            val secObj = secEl as JsonObject
            val pid = (secObj["preset_id"] as? JsonPrimitive)?.contentOrNull
            assertNotNull("Section preset_id must be valid UUID", UUID.fromString(pid))
        }

        // Cross-device import: match by normalized title+artist (A5) even when track_id differs,
        // and preserve unresolved future section presets as null presetId.
        val trackA = ToneTrackDescriptor(id = "501", title = "Song A", artist = "Band A")
        val trackB = ToneTrackDescriptor(id = "502", title = "迷星叫", artist = "MyGO!!!!!")
        val crossDeviceJson = """
            {
              "schema": "miniplayer.tone.arrangement.v1",
              "exported_at": "2026-12-18T12:00:00Z",
              "arrangements": [
                {
                  "id": "${UUID.randomUUID()}",
                  "track_id": "ios_uuid_different",
                  "track_title": " 迷星叫 ",
                  "track_artist": "mygo!!!!!",
                  "default_preset_name": "J-Rock Clean",
                  "updated_at": "2026-12-18T12:00:00Z",
                  "sections": [
                    { "id": "s1", "label": "Verse", "start_ms": 0, "end_ms": 10000, "preset_name": "J-Rock Rhythm" },
                    { "id": "s2", "label": "Solo", "start_ms": 10000, "end_ms": 25000, "preset_name": "Future Custom Lead" }
                  ]
                }
              ]
            }
        """.trimIndent().toByteArray()

        val report = ToneInterchange.importArrangementsJson(
            data = crossDeviceJson,
            store = store,
            tracks = listOf(trackA, trackB),
            targetTrackId = "501",
            forceTargetTrack = false,
        )
        assertEquals(1, report.importedArrangements.size)
        assertTrue(report.unmatchedTrackTitles.isEmpty())
        val saved = store.arrangement("502")!!
        assertEquals(TonePackCatalog.PRESET_JROCK_ID, saved.sections[0].presetId)
        assertNull("Uninstalled section preset must stay null, never default", saved.sections[1].presetId)
        assertEquals("Future Custom Lead", saved.sections[1].presetName)
    }

    @Test
    fun songToneArrangementSplitMergeAndLoopingWorkDeterministically() {
        val clean = TonePackCatalog.builtInPreset(TonePackCatalog.PRESET_JROCK_CLEAN_ID)!!
        val crunch = TonePackCatalog.builtInPreset(TonePackCatalog.PRESET_JROCK_ID)!!
        val solo = TonePackCatalog.builtInPreset(TonePackCatalog.PRESET_JROCK_SOLO_ID)!!
        val dur = 120_000L

        assertFalse(SongToneArrangement.canSplit(emptyList(), 0L, dur))
        assertFalse(SongToneArrangement.canSplit(emptyList(), 499L, dur))
        assertFalse(SongToneArrangement.canSplit(emptyList(), dur - 499L, dur))
        assertTrue(SongToneArrangement.canSplit(emptyList(), 30_000L, dur))

        var arr = SongToneArrangement(trackId = "77", trackTitle = "Test")
        val (arr1, s2) = arr.splitSection(30_000L, dur, defaultPreset = clean, newSectionPreset = crunch)!!
        arr = arr1
        assertEquals(2, arr.sections.size)
        assertEquals(0L, arr.sections[0].startMs)
        assertEquals(30_000L, arr.sections[0].endMs)
        assertEquals("S1", arr.sections[0].label)
        assertEquals(30_000L, s2.startMs)
        assertEquals(dur, s2.endMs)
        assertEquals("S2", s2.label)

        // Cannot split within 500ms of existing divider at 30_000
        assertFalse(SongToneArrangement.canSplit(arr.sections, 30_300L, dur))
        assertTrue(SongToneArrangement.canSplit(arr.sections, 75_000L, dur))

        val (arr2, s3) = arr.splitSection(75_000L, dur, defaultPreset = clean, newSectionPreset = solo)!!
        arr = arr2
        assertEquals(3, arr.sections.size)
        assertEquals("S3", s3.label)
        assertEquals(75_000L, arr.sections[1].endMs)
        assertEquals(75_000L, arr.sections[2].startMs)

        // Playhead at exact end (dur) still resolves last section for looping
        assertEquals(s3.id, arr.sectionForLooping(dur, dur)?.id)

        // Remove middle section -> merges into previous section cleanly
        arr = arr.removeSectionAndMerge(arr.sections[1].id)!!
        assertEquals(2, arr.sections.size)
        assertEquals(0L, arr.sections[0].startMs)
        assertEquals(75_000L, arr.sections[0].endMs)
        assertEquals(75_000L, arr.sections[1].startMs)
        assertEquals(dur, arr.sections[1].endMs)
    }

    companion object {
        private val ISO8601_NO_FRACTION_REGEX = Regex("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z$")
    }
}

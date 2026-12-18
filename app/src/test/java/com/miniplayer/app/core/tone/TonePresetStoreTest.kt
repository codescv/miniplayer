package com.miniplayer.app.core.tone

import java.io.File
import java.nio.file.Files
import java.util.UUID
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class TonePresetStoreTest {
    private lateinit var tempDir: File

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("tone_store_test_").toFile()
    }

    @After
    fun tearDown() {
        tempDir.deleteRecursively()
    }

    @Test
    fun builtInPresetsAreStrictlyReadOnlyAndCustomPresetsCrudPersistCleanly() {
        val file = File(tempDir, "tone_presets.json")
        val cache = File(tempDir, "cache")
        val store = TonePresetStore(file = file, cacheRootDir = cache)

        assertEquals(10, store.presets.size)
        assertEquals(10, store.builtInPresets.size)
        assertEquals(0, store.customPresets.size)

        // Built-in preset rejects in-place save, spoofed isBuiltIn=false save, rename, and delete
        val builtIn = store.preset(TonePackCatalog.PRESET_JROCK_ID)!!
        assertFalse(store.savePreset(builtIn.copy(ampInputTrimDb = 9.5f)))
        assertFalse(store.savePreset(builtIn.copy(isBuiltIn = false, ampInputTrimDb = 9.5f)))
        assertFalse(store.renamePreset(TonePackCatalog.PRESET_JROCK_ID, "Hacked"))
        assertFalse(store.deletePreset(TonePackCatalog.PRESET_JROCK_ID))
        assertEquals("J-Rock Rhythm", store.preset(TonePackCatalog.PRESET_JROCK_ID)?.name)
        assertEquals(0.5f, store.preset(TonePackCatalog.PRESET_JROCK_ID)!!.ampInputTrimDb, 0.001f)

        // Save As (duplicatePreset) creates editable custom preset
        val copy = store.duplicatePreset(builtIn, "My Bocchi Solo")
        assertFalse(copy.isBuiltIn)
        assertEquals("", copy.descriptionZh)
        assertEquals(11, store.presets.size)
        assertEquals(10, store.builtInPresets.size)
        assertEquals(1, store.customPresets.size)

        assertTrue(store.renamePreset(copy.id, "Kessoku Solo"))
        assertEquals("Kessoku Solo", store.preset(copy.id)?.name)

        val edited = store.preset(copy.id)!!.copy(ampInputTrimDb = 3.0f)
        assertTrue(store.savePreset(edited))
        assertEquals(3.0f, store.preset(copy.id)!!.ampInputTrimDb, 0.001f)

        // I/O calibration presets
        store.updateIOSettings { it.withInterfacePreset(AudioInterfacePreset.RODE_AI1) }
        assertEquals(12.0f, store.ioSettings.interfaceDbu, 0.01f)
        assertEquals(0, store.ioSettings.inputChannel)
        store.updateIOSettings { it.withInterfacePreset(AudioInterfacePreset.SCARLETT_GEN4) }
        assertEquals(12.5f, store.ioSettings.interfaceDbu, 0.01f)
        assertEquals(1, store.ioSettings.inputChannel)

        // Persistence round-trip across store reload
        store.flush()
        val reloaded = TonePresetStore(file = file, cacheRootDir = cache)
        assertEquals(11, reloaded.presets.size)
        assertEquals("Kessoku Solo", reloaded.preset(copy.id)?.name)
        assertEquals(3.0f, reloaded.preset(copy.id)!!.ampInputTrimDb, 0.001f)
        assertEquals(AudioInterfacePreset.SCARLETT_GEN4, reloaded.ioSettings.interfacePreset)

        // Delete custom preset
        assertTrue(reloaded.deletePreset(copy.id))
        assertEquals(10, reloaded.presets.size)
        assertEquals(0, reloaded.customPresets.size)
    }

    @Test
    fun legacyV1ToV5StoreMigratesRetiredBuiltInPresetIdsAndAssetIds() {
        val file = File(tempDir, "legacy_store.json")
        val cache = File(tempDir, "cache")
        val customId = UUID.randomUUID().toString().uppercase()
        val legacySnap = ToneStoreSnapshot(
            version = 4,
            presets = listOf(
                TonePreset(
                    id = "A1000001-4E41-4D00-8001-000000000001", // retired built-in -> dropped
                    name = "Old JRock",
                    isBuiltIn = true,
                ),
                TonePreset(
                    id = customId,
                    name = "My Legacy Custom",
                    isBuiltIn = false,
                    ampNamAssetId = "builtin.amp.jcm900_chb_g12",      // -> builtin.amp.jcm900_crunch
                    pedalNamAssetId = "builtin.pedal.klon_bb_high",    // -> builtin.pedal.klon_bb_stack
                    cabIrAssetId = "builtin.ir.lt_tv_mix7",            // -> builtin.ir.marsh_greenback
                ),
            ),
            selectedPresetId = "A1000006-4E41-4D00-8001-000000000006", // -> PRESET_MAYER_SOLO_ID
            arrangementsByTrackId = mapOf(
                "99" to SongToneArrangement(
                    trackId = "99",
                    trackTitle = "Old Track",
                    defaultPresetId = "A1000007-4E41-4D00-8001-000000000007", // -> PRESET_JROCK_CLEAN_ID
                    sections = listOf(
                        SongToneSection(
                            id = "sec1",
                            label = "Solo",
                            startMs = 0L,
                            endMs = 15_000L,
                            presetId = "A1000011-4E41-4D00-8001-000000000011", // -> PRESET_CLAPTON_TWEED_ID
                            presetName = "Old Tweed",
                        ),
                    ),
                ),
            ),
        )
        file.writeText(Json { encodeDefaults = true }.encodeToString(legacySnap))

        val store = TonePresetStore(file = file, cacheRootDir = cache)
        assertEquals(11, store.presets.size) // 10 canonical built-ins + 1 custom
        assertEquals(TonePackCatalog.PRESET_MAYER_SOLO_ID, store.selectedPresetId)

        val migratedCustom = store.preset(customId)!!
        assertEquals("builtin.amp.jcm900_crunch", migratedCustom.ampNamAssetId)
        assertEquals("builtin.pedal.klon_bb_stack", migratedCustom.pedalNamAssetId)
        assertEquals("builtin.ir.marsh_greenback", migratedCustom.cabIrAssetId)

        val migratedArr = store.arrangement("99")!!
        assertEquals(TonePackCatalog.PRESET_JROCK_CLEAN_ID, migratedArr.defaultPresetId)
        assertEquals(TonePackCatalog.PRESET_CLAPTON_TWEED_ID, migratedArr.sections.single().presetId)
    }

    @Test
    fun customAssetsCacheSanitizeAndCleanupDanglingCustomPresetRefs() {
        val store = TonePresetStore(file = File(tempDir, "store.json"), cacheRootDir = File(tempDir, "cache"))
        assertEquals("evil.nam", TonePresetStore.sanitizeFileName("../../etc/evil.nam"))
        assertEquals("tone_asset", TonePresetStore.sanitizeFileName("..."))

        val fakeNam = """{"architecture":"Linear","config":{},"weights":[1.0]}""".toByteArray()
        val asset = store.saveAssetData(
            data = fakeNam,
            suggestedFileName = "../my_amp.nam",
            name = "My Custom Amp",
            author = "Tester",
            kind = ToneAssetKind.AMP,
            architecture = "NAM",
        )
        assertNotNull(store.resolveCustomFile(asset))
        assertTrue(store.cacheSizeBytes() >= fakeNam.size.toLong())

        val imgFile = store.saveAssetImage(byteArrayOf(1, 2, 3, 4), asset.id, remoteUrl = "https://cdn.tone3000.com/x.jpg")
        assertNotNull(imgFile)
        assertNotNull(store.imageFile(store.asset(asset.id)!!))

        val custom = store.duplicatePreset(TonePackCatalog.builtInPresets.first(), "Uses Custom Amp")
        assertTrue(store.savePreset(custom.copy(ampNamAssetId = asset.id)))

        store.removeCustomAsset(asset.id)
        assertNull(store.asset(asset.id))
        assertNull(store.preset(custom.id)?.ampNamAssetId)
        assertFalse(imgFile!!.exists())
    }
}

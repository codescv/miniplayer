package com.miniplayer.app.core.tone

import com.miniplayer.app.core.i18n.ResolvedLanguage
import java.io.File
import java.util.UUID
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TonePackCatalogTest {
    private val json = Json { ignoreUnknownKeys = true }

    private fun assetsRootDir(): File {
        val candidates = listOf(
            File("src/main/assets"),
            File("app/src/main/assets"),
        )
        return candidates.firstOrNull { it.isDirectory }
            ?: error("Could not locate src/main/assets from cwd=${File(".").absolutePath}")
    }

    @Test
    fun catalogCountsFamiliesAndBundledFilesMatchIosV143Exactly() {
        assertEquals(48, TonePackCatalog.builtInAmps.size)
        assertEquals(16, TonePackCatalog.builtInPedals.size)
        assertEquals(12, TonePackCatalog.builtInIRs.size)
        assertEquals(4, TonePackCatalog.builtInAuditionModes.size)
        assertEquals(10, TonePackCatalog.builtInPresets.size)

        val ampFamilies = ToneAssetFamily.group(TonePackCatalog.builtInAmps)
        val pedalFamilies = ToneAssetFamily.group(TonePackCatalog.builtInPedals)
        assertEquals("Expected 19 Amp/Full-Rig Gear Families", 19, ampFamilies.size)
        assertEquals("Expected 7 Pedal Gear Families", 7, pedalFamilies.size)

        // Verify John Mayer 3-Amp Trio collapses FULL_RIG + 2 AMPs into ONE family with 3 stages
        val mayerTrio = ampFamilies.firstOrNull { it.id == "builtin.family.mayer_trio" }
        assertNotNull("Expected builtin.family.mayer_trio family", mayerTrio)
        assertEquals(3, mayerTrio!!.stages.size)
        assertEquals("builtin.amp.mayer_trio_3in1", mayerTrio.stages[0].id)
        assertEquals(ToneAssetKind.FULL_RIG, mayerTrio.stages[0].kind)
        assertEquals("builtin.amp.mayer_trio_od", mayerTrio.stages[1].id)
        assertEquals(ToneAssetKind.AMP, mayerTrio.stages[1].kind)
        assertEquals("builtin.amp.mayer_trio_lead", mayerTrio.stages[2].id)
        assertEquals(ToneAssetKind.AMP, mayerTrio.stages[2].kind)

        // All 4 DI audition WAVs exist under assets/tone/di/
        val assetsRoot = assetsRootDir()
        for (mode in TonePackCatalog.builtInAuditionModes) {
            val rel = TonePackCatalog.bundledAuditionAssetPath(mode)
            assertNotNull(rel)
            val file = File(assetsRoot, rel!!)
            assertTrue("Missing DI loop: ${file.absolutePath}", file.isFile)
            assertTrue("DI loop is not RIFF WAVE: ${file.name}", ToneInterchange.isValidWavHeader(file.readBytes()))
        }
    }

    @Test
    fun all64BundledNamsMatchGearTypeInvariantAndAll76AssetsExistWithLocalizedSummaries() {
        val assetsRoot = assetsRootDir()
        var namCount = 0
        var irCount = 0
        var fullRigCount = 0

        for (asset in TonePackCatalog.allBuiltInAssets) {
            val src = asset.source as ToneAssetSource.Bundled
            val file = File(assetsRoot, src.relativePath)
            assertTrue("Missing bundled asset ${asset.id} at ${file.absolutePath}", file.isFile)
            assertFalse("Blank zh summary on ${asset.id}", asset.summary(ResolvedLanguage.ZH).isBlank())
            assertFalse("Blank en summary on ${asset.id}", asset.summary(ResolvedLanguage.EN).isBlank())
            assertFalse("Blank ja summary on ${asset.id}", asset.summary(ResolvedLanguage.JA).isBlank())

            val bytes = file.readBytes()
            if (asset.kind == ToneAssetKind.IR) {
                irCount++
                assertTrue("Invalid WAV header on ${asset.id}", ToneInterchange.isValidWavHeader(bytes))
            } else {
                namCount++
                if (asset.kind == ToneAssetKind.FULL_RIG) fullRigCount++
                val root = json.parseToJsonElement(bytes.toString(Charsets.UTF_8)) as? JsonObject
                assertNotNull("Invalid JSON in ${asset.id}", root)
                val metadata = root!!["metadata"] as? JsonObject
                assertNotNull("Missing metadata in ${asset.id}", metadata)
                val gearType = (metadata!!["gear_type"] as? JsonPrimitive)?.contentOrNull
                assertNotNull("Missing metadata.gear_type in ${asset.id}", gearType)
                val expected = when (asset.kind) {
                    ToneAssetKind.AMP -> "amp"
                    ToneAssetKind.FULL_RIG -> "amp_cab"
                    ToneAssetKind.PEDAL -> "pedal"
                    ToneAssetKind.IR -> error("unreachable")
                }
                assertEquals("gear_type mismatch on ${asset.id}", expected, gearType)
            }
        }
        assertEquals(64, namCount)
        assertEquals(12, irCount)
        assertEquals(4, fullRigCount)
    }

    @Test
    fun all10BuiltInPresetsHaveValidUuidsLocalizedDescriptionsAndValidAssetRefs() {
        for (preset in TonePackCatalog.builtInPresets) {
            assertTrue("Built-in preset must have isBuiltIn=true: ${preset.name}", preset.isBuiltIn)
            assertNotNull("Preset ID must be valid RFC-4122 UUID: ${preset.id}", UUID.fromString(preset.id))
            assertFalse("Blank zh description on ${preset.name}", preset.description(ResolvedLanguage.ZH).isBlank())
            assertFalse("Blank en description on ${preset.name}", preset.description(ResolvedLanguage.EN).isBlank())
            assertFalse("Blank ja description on ${preset.name}", preset.description(ResolvedLanguage.JA).isBlank())
            preset.ampNamAssetId?.let { id ->
                assertNotNull("Missing amp asset $id in ${preset.name}", TonePackCatalog.builtInAsset(id))
            }
            preset.pedalNamAssetId?.let { id ->
                assertNotNull("Missing pedal asset $id in ${preset.name}", TonePackCatalog.builtInAsset(id))
            }
            preset.cabIrAssetId?.let { id ->
                assertNotNull("Missing IR asset $id in ${preset.name}", TonePackCatalog.builtInAsset(id))
            }
        }
    }

    @Test
    fun delayBpmMathMeterMathTunerFormatterAndPackedParametersWorkAccurately() {
        assertEquals(500.0f, DelaySubdivision.QUARTER.milliseconds(120.0), 0.1f)
        assertEquals(250.0f, DelaySubdivision.EIGHTH.milliseconds(120.0), 0.1f)
        assertEquals(375.0f, DelaySubdivision.DOTTED_EIGHTH.milliseconds(120.0), 0.1f)

        assertEquals(AudioMeterMath.SILENCE_DB, AudioMeterMath.linearToDb(0f), 0.01f)
        assertEquals(0.0f, AudioMeterMath.linearToDb(1.0f), 0.01f)
        assertEquals(0.5f, AudioMeterMath.normalizedLevelFromDb(-30.0f), 0.001f)
        assertEquals("-∞", AudioMeterMath.formatDb(-70f))
        assertEquals("-18", AudioMeterMath.formatDb(-18.2f))

        assertEquals("E2", TunerNoteFormatter.noteLabel(40))
        assertEquals("A2", TunerNoteFormatter.noteLabel(45))
        assertEquals("E4", TunerNoteFormatter.noteLabel(64))
        assertEquals("--", TunerNoteFormatter.noteLabel(-1))

        val preset = TonePackCatalog.builtInPresets.first()
        val packed = preset.toPackedParameters(
            io = ToneIOSettings(inputChannel = 1, interfaceDbu = 12.5f, guitarMixLevel = 1.2f),
            monitorEnabled = true,
            tunerMute = false,
            auditionMode = ToneAuditionMode.BUILT_IN_JROCK,
            recordDI = false,
            trackBpm = 120.0,
            sectionLevelOffsetDb = 2.0f,
            sectionPan = -0.5f,
        )
        assertEquals(NativeAmpBridge.BOOL_COUNT, packed.bools.size)
        assertEquals(NativeAmpBridge.INT_COUNT, packed.ints.size)
        assertEquals(NativeAmpBridge.FLOAT_COUNT, packed.floats.size)
        assertTrue(packed.bools[NativeAmpBridge.B_MONITOR_ENABLED])
        assertEquals(1, packed.ints[NativeAmpBridge.I_INPUT_CHANNEL])
        assertEquals(ToneDriveMode.PEDAL_NAM.dspOrdinal, packed.ints[NativeAmpBridge.I_DRIVE_MODE])
        assertEquals(ToneAuditionMode.BUILT_IN_JROCK.dspOrdinal, packed.ints[NativeAmpBridge.I_AUDITION_SOURCE])
        assertEquals(250.0f, packed.floats[NativeAmpBridge.F_DELAY_TIME_MS], 0.1f)
        assertEquals(2.0f, packed.floats[NativeAmpBridge.F_SECTION_LEVEL_OFFSET_DB], 0.01f)
        assertEquals(-0.5f, packed.floats[NativeAmpBridge.F_SECTION_PAN], 0.01f)
    }
}

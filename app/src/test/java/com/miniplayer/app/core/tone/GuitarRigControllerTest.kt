package com.miniplayer.app.core.tone

import android.media.AudioDeviceInfo
import com.miniplayer.app.core.diag.AppDiagLog
import com.miniplayer.app.core.model.MediaItem
import com.miniplayer.app.core.model.PracticeState
import com.miniplayer.app.player.PlaybackSnapshot
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class GuitarRigControllerTest {
    private lateinit var tempDir: File
    private lateinit var scope: CoroutineScope
    private lateinit var store: TonePresetStore
    private lateinit var tone3000: Tone3000Client
    private lateinit var fakeEngine: FakeAmpEnginePort
    private lateinit var fakeRoute: FakeAudioRouteMonitorPort
    private lateinit var fakeFgs: FakeGuitarFgsPort
    private lateinit var fakePlayback: FakeGuitarPlaybackPort
    private lateinit var fakeEffectGuard: FakeInputEffectGuard
    private lateinit var fakeDirectUsb: FakeDirectUsbAudioPort
    private lateinit var controller: GuitarRigController

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("guitar_rig_ctrl_test_").toFile()
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        store = TonePresetStore(File(tempDir, "tone_presets.json"), File(tempDir, "cache"))
        tone3000 = Tone3000Client(secrets = InMemoryToneSecretStore(), ioDispatcher = Dispatchers.Unconfined)
        fakeEngine = FakeAmpEnginePort()
        fakeRoute = FakeAudioRouteMonitorPort()
        fakeFgs = FakeGuitarFgsPort()
        fakePlayback = FakeGuitarPlaybackPort()
        fakeEffectGuard = FakeInputEffectGuard()
        fakeDirectUsb = FakeDirectUsbAudioPort()
        controller = GuitarRigController(
            context = null,
            store = store,
            tone3000 = tone3000,
            ampEngine = fakeEngine,
            routeMonitor = fakeRoute,
            scope = scope,
            assetByteLoader = { path -> "FAKE_BYTES_$path".toByteArray() },
            fgsController = fakeFgs,
            ioDispatcher = Dispatchers.Unconfined,
            audioControlDispatcher = Dispatchers.Unconfined,
            routeDebounceMs = 0L,
            meterPollIntervalMs = 60_000L, // unit tests invoke pollMetersOnce directly
            inputEffectGuard = fakeEffectGuard,
            directUsbPort = fakeDirectUsb,
        )
    }

    @After
    fun tearDown() {
        scope.cancel()
        tempDir.deleteRecursively()
    }

    @Test
    fun fullRigVsAmpHeadCabIrRule_enforcedOnSelectStageAndApplyImportedAsset_P3() {
        // Start on J-Rock Rhythm (AMP with cabEnabled=true)
        assertTrue(controller.uiState.value.editingPreset.cabEnabled)

        // Switch to John Mayer 3-Amp Trio (3-in-1) FULL_RIG -> cabEnabled MUST become false
        val trio3in1 = TonePackCatalog.builtInAsset("builtin.amp.mayer_trio_3in1")!!
        assertEquals(ToneAssetKind.FULL_RIG, trio3in1.kind)
        controller.selectStage(trio3in1, ToneAssetKind.AMP)
        assertEquals("builtin.amp.mayer_trio_3in1", controller.uiState.value.editingPreset.ampNamAssetId)
        assertFalse("FULL_RIG must disable Cab IR", controller.uiState.value.editingPreset.cabEnabled)

        // Clear cabIrAssetId to test default fallback when leaving FULL_RIG -> AMP
        controller.mutatePreset { it.copy(cabIrAssetId = null) }
        assertNull(controller.uiState.value.editingPreset.cabIrAssetId)

        // Switch from FULL_RIG -> AMP (`builtin.amp.mayer_trio_od`) -> cabEnabled=true + default IR!
        val trioOd = TonePackCatalog.builtInAsset("builtin.amp.mayer_trio_od")!!
        assertEquals(ToneAssetKind.AMP, trioOd.kind)
        controller.selectStage(trioOd, ToneAssetKind.AMP)
        assertEquals("builtin.amp.mayer_trio_od", controller.uiState.value.editingPreset.ampNamAssetId)
        assertTrue("AMP after FULL_RIG must re-enable Cab IR", controller.uiState.value.editingPreset.cabEnabled)
        assertEquals(
            TonePackCatalog.DEFAULT_CAB_IR_ASSET_ID,
            controller.uiState.value.editingPreset.cabIrAssetId,
        )

        // Also verify applyImportedAsset obeys identical P3 rule
        controller.applyImportedAsset(trio3in1)
        assertFalse(controller.uiState.value.editingPreset.cabEnabled)
        controller.mutatePreset { it.copy(cabIrAssetId = null) }
        controller.applyImportedAsset(trioOd)
        assertTrue(controller.uiState.value.editingPreset.cabEnabled)
        assertEquals(TonePackCatalog.DEFAULT_CAB_IR_ASSET_ID, controller.uiState.value.editingPreset.cabIrAssetId)
    }

    @Test
    fun liveMonitorFeedbackSafetyGuardMicPermissionFgsAndOfflineAuditionWork() {
        // 1. Default speaker route -> feedback safety blocks live monitor
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "Built-in Mic",
            outputName = "Speaker",
            isUSBInterface = false,
            isWiredSafeOutput = false,
            isBuiltInSpeaker = true,
            sampleRateHz = 48_000.0,
            inputChannelCount = 1,
            inputDeviceId = 1,
            outputDeviceId = 2,
        )
        controller.setLiveMonitor(true)
        assertFalse(controller.uiState.value.liveMonitorEnabled)
        assertTrue(controller.uiState.value.feedbackSafetyBlocked)
        assertFalse(fakeFgs.isRunning)

        // 2. Offline DI audition works WITHOUT mic permission and WITHOUT FGS!
        fakeFgs.permissionGranted = false
        controller.setAuditionMode(ToneAuditionMode.BUILT_IN_JROCK)
        assertEquals(ToneAuditionMode.BUILT_IN_JROCK, controller.uiState.value.auditionMode)
        assertTrue(fakeEngine.running)
        assertFalse("Offline audition must not request live input", fakeEngine.lastLiveInput)
        assertFalse("Offline audition must not start mic FGS", fakeFgs.isRunning)

        // Backgrounding suspends offline DI audition stream cleanly (§2.4 N3)
        controller.setAppInForeground(false)
        assertFalse(fakeEngine.running)
        controller.setAppInForeground(true)
        assertTrue(fakeEngine.running)

        // 3. Plug in Audient iD14 MKII -> auto-recognizes interface + allows live monitor after permission grant
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "Audient iD14",
            outputName = "Audient iD14",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            sampleRateHz = 48_000.0,
            inputChannelCount = 2,
            inputDeviceId = 10,
            outputDeviceId = 11,
        )
        controller.refreshAudioRoute(autoRecognizeInterface = true)
        assertEquals(AudioInterfacePreset.AUDIENT_ID14_MK2, controller.uiState.value.ioSettings.interfacePreset)

        // Missing mic permission queues PendingMicAction.LIVE_MONITOR
        controller.setLiveMonitor(true)
        assertEquals(PendingMicAction.LIVE_MONITOR, controller.uiState.value.pendingPermissionAction)
        assertFalse(controller.uiState.value.liveMonitorEnabled)

        // Granting permission starts FGS + full-duplex AAudio stream
        fakeFgs.permissionGranted = true
        controller.onRecordAudioPermissionResult(granted = true)
        assertNull(controller.uiState.value.pendingPermissionAction)
        assertTrue(controller.uiState.value.liveMonitorEnabled)
        assertTrue(fakeFgs.isRunning)
        assertTrue(fakeEngine.running)
        assertTrue(fakeEngine.lastLiveInput)

        // 4. Hot-unplug USB interface -> immediately disengages with feedback safety guard + stops FGS
        fakeRoute.currentSummary = AudioRouteSummary.DISCONNECTED
        controller.onSystemAudioRouteChanged()
        assertFalse(controller.uiState.value.liveMonitorEnabled)
        assertTrue(controller.uiState.value.feedbackSafetyBlocked)
        assertFalse(fakeFgs.isRunning)
    }

    @Test
    fun sampleRateChangeForcesAssetAndDiAuditionReload() {
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "RØDE AI-1",
            outputName = "RØDE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            sampleRateHz = 44_100.0,
            inputChannelCount = 2,
            inputDeviceId = 20,
            outputDeviceId = 21,
        )
        fakeEngine.streamSampleRate = 44_100
        fakeFgs.permissionGranted = true
        val ampLoadsBefore = fakeEngine.ampLoadCount
        val diLoadsBefore = fakeEngine.auditionLoadCount

        controller.refreshAudioRoute(autoRecognizeInterface = true)
        assertEquals(AudioInterfacePreset.RODE_AI1, controller.uiState.value.ioSettings.interfacePreset)
        controller.setLiveMonitor(true)

        assertTrue("Sample rate change 48k->44.1k must force reload Amp NAM", fakeEngine.ampLoadCount > ampLoadsBefore)
        assertTrue("Sample rate change 48k->44.1k must reload 4 DI loops", fakeEngine.auditionLoadCount >= diLoadsBefore + 4)
    }

    @Test
    fun playbackBindingBpmDelaySyncArrangementsReloadAndDiagnosticsWork_P2_A4_A5() {
        val track = MediaItem(
            itemId = 777L,
            documentUri = "content://doc/777",
            rootId = 1L,
            parentRelPath = "Rock",
            fileName = "song.flac",
            mimeType = "audio/flac",
            isVideo = false,
            sizeBytes = 1024L,
            lastModified = 100L,
            durationMs = 180_000L,
            title = "Seishun Complex",
            artist = "Kessoku Band",
        )
        fakePlayback.playbackSnapshot.value = PlaybackSnapshot(
            currentItem = track,
            positionMs = 0L,
            durationMs = 180_000L,
            isPlaying = true,
        )
        fakePlayback.practiceState.value = PracticeState(itemId = 777L, bpm = 150, bpmPrecise = 150.0)

        // Bind playback port -> syncs currentTrackBpm + Delay BPM sync
        controller.bindPlaybackPort(fakePlayback)
        assertEquals(150.0, controller.uiState.value.currentTrackBpm!!, 0.01)
        // J-Rock Rhythm uses DelaySubdivision.EIGHTH -> 60000/150 * 0.5 = 200ms
        assertEquals(200.0f, fakeEngine.lastFloats[NativeAmpBridge.F_DELAY_TIME_MS], 0.1f)

        // Split arrangement at playhead (40s) -> creates S1 [0..40s] & S2 [40s..180s] keyed by itemId.toString() ("777")
        val created = controller.splitArrangementSectionAtPlayhead(overridePositionMs = 40_000L, overrideDurationMs = 180_000L)
        assertNotNull(created)
        val arr = controller.uiState.value.currentTrackArrangement!!
        assertEquals("777", arr.trackId)
        assertEquals(2, arr.sections.size)

        // Assign J-Rock Solo to S2 and advance playhead into S2 -> auto-switches preset!
        val soloPreset = TonePackCatalog.builtInPreset(TonePackCatalog.PRESET_JROCK_SOLO_ID)!!
        controller.updateArrangementSectionPreset(arr.sections[1].id, soloPreset)
        fakePlayback.playbackSnapshot.value = fakePlayback.playbackSnapshot.value.copy(positionMs = 50_000L)
        assertEquals(TonePackCatalog.PRESET_JROCK_SOLO_ID, controller.uiState.value.editingPreset.id)

        // External store mutation + reloadFromStore / reloadArrangementsFromStore (P2 + LAN callback)
        val custom = store.duplicatePreset(soloPreset, "LAN Synced Lead")
        controller.reloadFromStore(selectPresetId = custom.id)
        assertEquals(custom.id, controller.uiState.value.editingPreset.id)

        // Render telemetry flush + diagnosticsLines (P2)
        fakeEngine.telemetryToDrain = NativeAmpRenderTelemetry.empty().copy(
            callbackCount = 100L,
            lastFrames = 64,
            renderTotalNs = 25_000_000L,
            renderMaxNs = 400_000L,
            dspOptimized = true,
            lifetimeCallbacks = 100L,
        )
        AppDiagLog.shared.clear()
        val diagLines = controller.diagnosticsLines()
        assertEquals(3, diagLines.size)
        assertTrue(diagLines[0].startsWith("AudioRoute:"))
        assertTrue(diagLines[1].startsWith("GuitarRig:"))
        assertTrue(diagLines[2].startsWith("RenderPerf:"))
        assertTrue(
            "flushRenderTelemetryIfNeeded must emit AUDIO_PERF log",
            AppDiagLog.shared.snapshotLast(10).any { it.contains("[AUDIO_PERF]") },
        )

        // Unbind & rebind playback port cleanly (Amendment A4)
        controller.unbindPlaybackPort(fakePlayback)
        controller.toggleBindPresetToCurrentTrack() // safe no-op when unbound
        controller.bindPlaybackPort(fakePlayback)
        controller.toggleBindPresetToCurrentTrack()
        assertEquals(custom.id, fakePlayback.practiceState.value.tonePresetId)
    }

    @Test
    fun presetSaveAsRevertExportAndInterchangeImportWorkEndToEnd() = runBlocking {
        // Built-in preset cannot be saved in place, only Save As
        controller.mutatePreset { it.copy(ampOutputDb = 4.5f) }
        assertTrue(controller.uiState.value.hasUnsavedChanges)
        assertFalse(controller.saveCurrentPreset())

        assertTrue(controller.revertUnsavedChanges())
        assertFalse(controller.uiState.value.hasUnsavedChanges)

        val custom = controller.saveAsNewPreset("My Arena Tone")
        assertFalse(custom.isBuiltIn)
        controller.mutatePreset { it.copy(ampOutputDb = 3.5f) }
        assertTrue(controller.saveCurrentPreset())
        assertEquals(3.5f, store.preset(custom.id)!!.ampOutputDb, 0.01f)

        // Export to cacheDir/exports/ and re-import via importInterchangeBytes
        val exportsDir = File(tempDir, "exports")
        val exportedFile = controller.exportPresetsToCacheFile(onlyCurrent = true, exportsDir = exportsDir)
        assertNotNull(exportedFile)
        assertTrue(exportedFile!!.name.endsWith(".playtone"))
        val importedPresets = controller.importInterchangeBytes(exportedFile.readBytes(), emptyList())
        assertTrue(importedPresets)
    }

    @Test
    fun inputPresetChangeRebuildsLiveStreamAndAppearsInDiagnostics() {
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            sampleRateHz = 48_000.0,
            inputChannelCount = 1,
            inputDeviceId = 1104,
            outputDeviceId = 1093,
            inputSupportsHighResPcm = true,
            unprocessedInputSupported = false,
            inputEncodingsSummary = "I16,I24",
        )
        fakeFgs.permissionGranted = true
        controller.refreshAudioRoute(autoRecognizeInterface = true)
        controller.setLiveMonitor(true)
        assertEquals(0, fakeEngine.lastRequestedInputPreset)
        assertEquals(
            NativeAmpBridge.INPUT_FLAG_PREFER_HIGH_RES or
                NativeAmpBridge.INPUT_FLAG_UNPROCESSED_UNSUPPORTED or
                NativeAmpBridge.INPUT_FLAG_USB_DEVICE or
                NativeAmpBridge.INPUT_FLAG_ALLOW_EXCLUSIVE_OUTPUT,
            fakeEngine.lastInputFlags,
        )

        controller.updateIOSettings { it.copy(inputPreset = AndroidInputPreset.CAMCORDER, inputGainDb = -18f) }
        assertEquals(AndroidInputPreset.CAMCORDER.aaudioValue, fakeEngine.lastRequestedInputPreset)
        assertEquals(-18f, fakeEngine.lastFloats[NativeAmpBridge.F_INPUT_GAIN_DB], 1e-4f)

        val diag = controller.diagnosticsLines().joinToString("\n")
        assertTrue("Diagnostics should include inPreset", diag.contains("inPreset=UNPROC(req=camcorder)"))
        assertTrue("Diagnostics should include inFmt", diag.contains("inFmt=I24(hw=I24)"))
        assertTrue("Diagnostics should include inEnc", diag.contains("inEnc=[I16,I24]"))
        assertTrue("Diagnostics should include unprocProp=false", diag.contains("unprocProp=false"))
        assertTrue("Diagnostics should include sid=42", diag.contains("sid=42"))
        assertTrue("Diagnostics should include adpf=1", diag.contains("adpf=1"))
        assertTrue("Diagnostics should include inGainDb=-18.0", diag.contains("inGainDb=-18.0"))
        assertTrue("Diagnostics should include InputEffects", diag.contains("InputEffects: fx=(sid=42 agc=off(was=on))"))
        assertEquals(listOf(42, 42), fakeEffectGuard.attachedSessions)
        assertTrue("Effect guard should release prior effects before stream rebuild", fakeEffectGuard.releaseCount >= 2)

        controller.setLiveMonitor(false)
        assertTrue("Effect guard should release when live monitor stops", fakeEffectGuard.releaseCount >= 3)

        val perfLine = GuitarRigController.formatRenderTelemetry(
            t = NativeAmpRenderTelemetry.empty().copy(callbackCount = 10, sampleRate = 48_000.0, lastFrames = 192),
            status = fakeEngine.getAudioStatus(),
            reason = "test",
            mode = "liveInput",
            isPlaying = false,
            inputGainDb = 0f,
            rawInPeakLinear = 0.977f,
            rawInRmsLinear = 0.5f,
            inPeakLinear = 0.977f,
            outPeakLinear = 0.5f,
            inClip = true,
            limHit = true,
            requestedInputDeviceId = 1104,
        )
        assertTrue("Telemetry should include exact rawIn peak+rms", perfLine.contains("rawIn=-0.2[pk=0.977,rms=-6]"))
        assertTrue("Telemetry should include inDev and sid", perfLine.contains("inDev=1104(req=1104) sid=42"))

        // Verify computeInputFlags edge cases & AndroidInputEffectGuard formatting helpers
        assertEquals(
            NativeAmpBridge.INPUT_FLAG_PREFER_HIGH_RES or
                NativeAmpBridge.INPUT_FLAG_USB_DEVICE or
                NativeAmpBridge.INPUT_FLAG_ALLOW_EXCLUSIVE_OUTPUT,
            GuitarRigController.computeInputFlags(
                AudioRouteSummary(isUSBInterface = true, inputSupportsHighResPcm = false, inputEncodingsSummary = "", unprocessedInputSupported = true),
            ),
        )
        assertEquals(
            NativeAmpBridge.INPUT_FLAG_PREFER_HIGH_RES or NativeAmpBridge.INPUT_FLAG_USB_DEVICE,
            GuitarRigController.computeInputFlags(
                AudioRouteSummary(isUSBInterface = true, inputSupportsHighResPcm = false, inputEncodingsSummary = "", unprocessedInputSupported = true),
                allowExclusiveOutput = false,
            ),
        )
        assertEquals(
            NativeAmpBridge.INPUT_FLAG_ALLOW_EXCLUSIVE_OUTPUT,
            GuitarRigController.computeInputFlags(
                AudioRouteSummary(isUSBInterface = false, inputSupportsHighResPcm = false, inputEncodingsSummary = "I16", unprocessedInputSupported = true),
            ),
        )
        assertEquals(
            0,
            GuitarRigController.computeInputFlags(
                AudioRouteSummary(isUSBInterface = false, inputSupportsHighResPcm = false, inputEncodingsSummary = "I16", unprocessedInputSupported = true),
                allowExclusiveOutput = false,
            ),
        )
        assertEquals("UNPROC", AndroidInputEffectGuard.audioSourceLabel(9))
        assertEquals("CAMCORDER", AndroidInputEffectGuard.audioSourceLabel(5))
        assertEquals("I24", AndroidInputEffectGuard.encodingLabel(21))
        assertEquals("I32", AndroidInputEffectGuard.encodingLabel(22))
        assertEquals("none", AndroidInputEffectGuard.formatDescriptors(null))
    }

    @Test
    fun v145IoMigrationResetsLegacyUnprocessedWorkaroundOnce() {
        val dir = Files.createTempDirectory("miniplayer-io-mig").toFile()
        try {
            val storeFile = File(dir, "tone_store.json")
            // Simulate a v1.4.4 snapshot (no ioMigrationVersion) with UNPROCESSED + -30 dB pad
            storeFile.writeText(
                """
                {
                  "version": 6,
                  "ioSettings": {
                    "inputPreset": "unprocessed",
                    "inputGainDb": -30.0,
                    "bufferFrames": 64
                  }
                }
                """.trimIndent(),
            )
            val store1 = TonePresetStore(storeFile, File(dir, "cache"))
            store1.flush()
            assertEquals(AndroidInputPreset.AUTO, store1.ioSettings.inputPreset)
            assertEquals(0f, store1.ioSettings.inputGainDb, 1e-4f)
            assertEquals(ToneIOSettings.CURRENT_IO_MIGRATION_VERSION, store1.ioSettings.ioMigrationVersion)

            // Subsequent explicit user override must survive reload (one-time migration only)
            store1.updateIOSettings { it.copy(inputPreset = AndroidInputPreset.UNPROCESSED, inputGainDb = -24f) }
            store1.flush()
            val store2 = TonePresetStore(storeFile, File(dir, "cache"))
            assertEquals(AndroidInputPreset.UNPROCESSED, store2.ioSettings.inputPreset)
            assertEquals(-24f, store2.ioSettings.inputGainDb, 1e-4f)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun halPreClipDetectionAndSwitchToCleanUsbInput() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1181,
            outputDeviceId = 1170,
            inputChannelCount = 1,
            inputSupportsHighResPcm = true,
            unprocessedInputSupported = true,
            inputEncodingsSummary = "F32,I24",
        )
        controller.isMeterUIVisible = true
        controller.updateIOSettings {
            it.copy(inputPreset = AndroidInputPreset.UNPROCESSED, inputGainDb = -30f)
        }
        controller.setLiveMonitor(true)
        assertTrue(
            "USB flag must be passed to native startAudioStream",
            (fakeEngine.lastInputFlags and NativeAmpBridge.INPUT_FLAG_USB_DEVICE) != 0,
        )

        // Two consecutive HAL-clamped polls (rawPk=0.946, rawRms=0.50) latch halPreClipActive
        fakeEngine.metersToReturn = NativeAmpMeters(
            inputPeakLinear = 0.03f,
            inputRmsLinear = 0.015f,
            inputClipped = true,
            outputPeakLinear = 0.25f,
            outputRmsLinear = 0.1f,
            limiterActive = false,
            recordedDISeconds = 0f,
            isRecordingDI = false,
            rawInputPeakLinear = 0.946f,
            rawInputRmsLinear = 0.50f,
        )
        controller.pollMetersOnce()
        assertFalse(controller.telemetry.value.halPreClipActive)
        controller.pollMetersOnce()
        assertTrue(controller.telemetry.value.halPreClipActive)

        // One-tap recovery switches to GENERIC, resets -30 dB pad to 0 dB, and clears latches
        controller.switchToCleanUsbInput()
        assertEquals(AndroidInputPreset.GENERIC, controller.uiState.value.ioSettings.inputPreset)
        assertEquals(0f, controller.uiState.value.ioSettings.inputGainDb, 1e-4f)
        assertFalse(controller.telemetry.value.halPreClipActive)
        assertEquals(AndroidInputPreset.GENERIC.aaudioValue, fakeEngine.lastRequestedInputPreset)
    }

    @Test
    fun smartUsbHotInputAutoTrimAppliesOnceAndRespectsManualOverride() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1181,
            outputDeviceId = 1170,
            inputChannelCount = 1,
            inputSupportsHighResPcm = true,
            unprocessedInputSupported = false,
            inputEncodingsSummary = "I16",
        )
        controller.isMeterUIVisible = true
        controller.updateIOSettings { it.copy(inputPreset = AndroidInputPreset.GENERIC, inputGainDb = 0f) }
        controller.setLiveMonitor(true)

        val notices = mutableListOf<ToneNotice>()
        val collectJob = scope.launch { controller.notices.collect { notices.add(it) } }

        // Normal unity-gain DI (-12 dBFS peak = 0.25, RMS = 0.08) must NOT trigger auto-trim.
        fakeEngine.metersToReturn = NativeAmpMeters(
            inputPeakLinear = 0.25f,
            inputRmsLinear = 0.08f,
            inputClipped = false,
            outputPeakLinear = 0.30f,
            outputRmsLinear = 0.12f,
            limiterActive = false,
            recordedDISeconds = 0f,
            isRecordingDI = false,
            rawInputPeakLinear = 0.25f,
            rawInputRmsLinear = 0.08f,
        )
        repeat(5) { controller.pollMetersOnce() }
        assertEquals(0f, controller.uiState.value.ioSettings.inputGainDb, 1e-4f)
        assertTrue(notices.none { it is ToneNotice.UsbHotInputAutoTrimApplied })

        // Sustained OEM-boosted USB signal (GENERIC soft-limited at 0.750 / -2.5 dBFS, RMS 0.35)
        // triggers -18 dB auto-trim on the 4th poll.
        fakeEngine.metersToReturn = NativeAmpMeters(
            inputPeakLinear = 0.750f,
            inputRmsLinear = 0.35f,
            inputClipped = false,
            outputPeakLinear = 0.70f,
            outputRmsLinear = 0.40f,
            limiterActive = false,
            recordedDISeconds = 0f,
            isRecordingDI = false,
            rawInputPeakLinear = 0.750f,
            rawInputRmsLinear = 0.35f,
        )
        // Must NOT trigger when user intentionally boosted positive input gain (+6 dB).
        controller.updateIOSettings { it.copy(inputGainDb = 6f) }
        repeat(5) { controller.pollMetersOnce() }
        assertEquals(6f, controller.uiState.value.ioSettings.inputGainDb, 1e-4f)

        // Reset back to 0 dB -> triggers on the 4th sustained poll.
        controller.updateIOSettings { it.copy(inputGainDb = 0f) }
        controller.pollMetersOnce()
        controller.pollMetersOnce()
        controller.pollMetersOnce()
        assertEquals(0f, controller.uiState.value.ioSettings.inputGainDb, 1e-4f)
        controller.pollMetersOnce()
        assertEquals(-18f, controller.uiState.value.ioSettings.inputGainDb, 1e-4f)
        assertEquals(-18f, fakeEngine.lastFloats[NativeAmpBridge.F_INPUT_GAIN_DB], 1e-4f)
        assertTrue(notices.any { it == ToneNotice.UsbHotInputAutoTrimApplied(-18) })

        // If the user explicitly raises inputGainDb back to 0 dB in the same USB session,
        // auto-trim MUST NOT fight their manual override.
        controller.updateIOSettings { it.copy(inputGainDb = 0f) }
        repeat(5) { controller.pollMetersOnce() }
        assertEquals(0f, controller.uiState.value.ioSettings.inputGainDb, 1e-4f)
        collectJob.cancel()
    }

    @Test
    fun exclusiveOutputYieldsToSharedWhenBackingTrackStarts() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1181,
            outputDeviceId = 1170,
            inputChannelCount = 1,
        )
        fakeEngine.outputSharingExclusiveToReturn = true
        val playback = FakeGuitarPlaybackPort()
        controller.bindPlaybackPort(playback)
        controller.setLiveMonitor(true)

        assertTrue(
            "Exclusive output should be requested while backing track is paused",
            (fakeEngine.lastInputFlags and NativeAmpBridge.INPUT_FLAG_ALLOW_EXCLUSIVE_OUTPUT) != 0,
        )
        assertEquals(1, fakeEngine.startStreamCount)

        // Starting Practice Mode backing track forces an immediate rebuild without EXCLUSIVE flag.
        fakeEngine.outputSharingExclusiveToReturn = false
        playback.playbackSnapshot.value = PlaybackSnapshot(isPlaying = true)

        assertEquals(2, fakeEngine.startStreamCount)
        assertEquals(
            0,
            fakeEngine.lastInputFlags and NativeAmpBridge.INPUT_FLAG_ALLOW_EXCLUSIVE_OUTPUT,
        )
    }

    @Test
    fun experimentalDirectUsb_engagesTier0_ignoresSyntheticAlsaDetach_andYieldsForBackingTrack() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1595,
            outputDeviceId = 1584,
            inputChannelCount = 1,
        )
        fakeDirectUsb.deviceInfo = DirectUsbDeviceInfo(
            deviceId = 1001,
            deviceName = "/dev/bus/usb/001/002",
            productName = "RODE AI-1",
            vendorId = 0x19f7,
            productId = 0x000a,
            hasPermission = true,
            audioInterfaceCount = 3,
        )
        val playback = FakeGuitarPlaybackPort()
        controller.bindPlaybackPort(playback)
        controller.updateIOSettings { it.copy(experimentalDirectUsb = true) }
        controller.setLiveMonitor(true)

        assertTrue("Direct USB Tier 0 should be active", controller.uiState.value.directUsbActive)
        assertEquals(1, fakeEngine.startDirectUsbCount)
        assertEquals(0, fakeEngine.startStreamCount)
        assertTrue(controller.uiState.value.routeSummary.inputName.startsWith("USB Direct - "))
        assertEquals(0, fakeDirectUsb.closeCount)

        // Synthetic ALSA AudioDeviceCallback removal caused by claimInterface(force=true) MUST be ignored.
        fakeRoute.currentSummary = AudioRouteSummary.DISCONNECTED
        controller.onSystemAudioRouteChanged(forceDisconnected = false)
        assertTrue("Direct USB must ignore synthetic ALSA removal", controller.uiState.value.directUsbActive)
        assertTrue(controller.uiState.value.liveMonitorEnabled)
        assertEquals(0, fakeDirectUsb.closeCount)

        // Diagnostics line reports active Tier 0 Direct USB.
        val diag = controller.diagnosticsLines().joinToString("\n")
        assertTrue(diag.contains("DirectUsb: enabled=true active=true uac=1 pkts=2"))

        // Starting Practice Mode backing track yields Direct USB -> closes USB handle -> falls back to AAudio SHARED.
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1595,
            outputDeviceId = 1584,
            inputChannelCount = 1,
        )
        playback.playbackSnapshot.value = PlaybackSnapshot(isPlaying = true)
        assertFalse("Direct USB must yield when backing track starts", controller.uiState.value.directUsbActive)
        assertEquals(1, fakeDirectUsb.closeCount)
        assertEquals(1, fakeEngine.startStreamCount)
    }

    @Test
    fun experimentalDirectUsb_permissionPromptAndNativeFailureFallbackToAAudio() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1595,
            outputDeviceId = 1584,
            inputChannelCount = 1,
        )
        fakeDirectUsb.deviceInfo = DirectUsbDeviceInfo(
            deviceId = 2002,
            deviceName = "/dev/bus/usb/001/003",
            productName = "RODE AI-1",
            vendorId = 0x19f7,
            productId = 0x000a,
            hasPermission = false,
            audioInterfaceCount = 3,
        )
        controller.updateIOSettings { it.copy(experimentalDirectUsb = true) }
        // Enabling while live monitor is off triggers permission request; deny first.
        assertEquals(1, fakeDirectUsb.permissionRequestCount)
        fakeDirectUsb.deliverPermissionResult(false)

        // Turning on Live Monitor without permission runs on Tier-1 AAudio and re-requests permission once.
        controller.setLiveMonitor(true)
        assertFalse(controller.uiState.value.directUsbActive)
        assertEquals(1, fakeEngine.startStreamCount)

        // Now user grants permission, but native ISO start fails (e.g. UAC2 / EACCES) -> closes handle & falls back cleanly.
        fakeEngine.directUsbFailReason = "UAC2 device detected"
        fakeDirectUsb.deviceInfo = fakeDirectUsb.deviceInfo!!.copy(hasPermission = true)
        controller.requestDirectUsbPermission(2002)
        fakeDirectUsb.deliverPermissionResult(true)

        assertFalse(controller.uiState.value.directUsbActive)
        assertEquals(1, fakeEngine.startDirectUsbCount)
        assertEquals(1, fakeDirectUsb.closeCount)
        assertEquals(2, fakeEngine.startStreamCount)
        assertTrue(controller.uiState.value.directUsbStatusSummary.contains("UAC2"))
    }

    @Test
    fun experimentalDirectUsb_physicalDetachDisengagesLiveMonitorSafely() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1595,
            outputDeviceId = 1584,
            inputChannelCount = 1,
        )
        fakeDirectUsb.deviceInfo = DirectUsbDeviceInfo(
            deviceId = 3003,
            deviceName = "/dev/bus/usb/001/004",
            productName = "RODE AI-1",
            vendorId = 0x19f7,
            productId = 0x000a,
            hasPermission = true,
            audioInterfaceCount = 3,
        )
        controller.updateIOSettings { it.copy(experimentalDirectUsb = true) }
        controller.setLiveMonitor(true)
        assertTrue(controller.uiState.value.directUsbActive)

        // Unplugging an unrelated USB device on the same hub must NOT disrupt active Direct USB.
        fakeDirectUsb.fireDetached(9999)
        assertTrue(controller.uiState.value.directUsbActive)
        assertTrue(controller.uiState.value.liveMonitorEnabled)
        assertEquals(0, fakeDirectUsb.closeCount)

        // Simulate physical USB cable unplug of the active audio interface.
        fakeRoute.currentSummary = AudioRouteSummary.DISCONNECTED
        fakeDirectUsb.deviceInfo = null
        fakeDirectUsb.fireDetached(3003)

        assertFalse(controller.uiState.value.directUsbActive)
        assertFalse(controller.uiState.value.liveMonitorEnabled)
        assertTrue(controller.uiState.value.feedbackSafetyBlocked)
        assertEquals(1, fakeDirectUsb.closeCount)
    }

    @Test
    fun experimentalDirectUsb_fallbackSuppressesRedundantReprobesDuringRoutineLiveControls() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - Audient iD14",
            outputName = "USB-Audio - Audient iD14",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1595,
            outputDeviceId = 1584,
            inputChannelCount = 2,
        )
        fakeDirectUsb.deviceInfo = DirectUsbDeviceInfo(
            deviceId = 4004,
            deviceName = "/dev/bus/usb/001/005",
            productName = "Audient iD14",
            vendorId = 0x2708,
            productId = 0x0008,
            hasPermission = true,
            audioInterfaceCount = 3,
        )
        fakeDirectUsb.unavailableReason = "UAC2 device not supported by Tier-0 UAC1 engine"

        val notices = mutableListOf<ToneNotice>()
        val collectJob = scope.launch { controller.notices.collect { notices.add(it) } }
        try {
            controller.refreshAudioRoute(autoRecognizeInterface = false)
            controller.updateIOSettings { it.copy(experimentalDirectUsb = true) }

            // Start via Tuner first -> probes Direct USB once, falls back to AAudio, emits 1 notice.
            controller.toggleTuner()
            assertFalse(controller.uiState.value.directUsbActive)
            assertEquals(1, fakeDirectUsb.openCount)
            assertEquals(1, fakeEngine.startStreamCount)
            assertEquals(1, notices.count { it is ToneNotice.DirectUsbFallback })

            // Turning Live Monitor on while Tuner is already streaming MUST NOT restart AAudio or re-probe USB.
            controller.setLiveMonitor(true)
            assertTrue(controller.uiState.value.liveMonitorEnabled)
            assertEquals(1, fakeDirectUsb.openCount)
            assertEquals(1, fakeEngine.startStreamCount)
            assertEquals(1, notices.count { it is ToneNotice.DirectUsbFallback })

            // Starting DI recording MUST NOT restart AAudio or re-probe USB.
            controller.toggleRecordDI()
            assertTrue(controller.uiState.value.isRecordingDI)
            assertEquals(1, fakeDirectUsb.openCount)
            assertEquals(1, fakeEngine.startStreamCount)
            assertEquals(1, notices.count { it is ToneNotice.DirectUsbFallback })
            controller.toggleRecordDI()

            // Switching built-in audition mode while Live Monitor is active MUST NOT restart AAudio or re-probe USB.
            controller.setAuditionMode(ToneAuditionMode.BUILT_IN_JROCK)
            assertEquals(ToneAuditionMode.BUILT_IN_JROCK, controller.uiState.value.auditionMode)
            assertEquals(1, fakeDirectUsb.openCount)
            assertEquals(1, fakeEngine.startStreamCount)
            assertEquals(1, notices.count { it is ToneNotice.DirectUsbFallback })
        } finally {
            collectJob.cancel()
        }
    }

    @Test
    fun tone3000CatalogSignOutFenceAndAutoSignOutSyncWork() = runBlocking {
        val secrets = InMemoryToneSecretStore().apply {
            write("publishable_key", "t3k_pub_test")
            write("access_token", "valid_tok")
            write("expires_at", (System.currentTimeMillis() / 1000.0 + 3600.0).toString())
        }
        val fetchEntered = CountDownLatch(1)
        val releaseFetch = CountDownLatch(1)
        val executor = Executors.newFixedThreadPool(2)
        val ioDisp = executor.asCoroutineDispatcher()
        try {
            val stubClient = Tone3000Client(
                secrets = secrets,
                ioDispatcher = ioDisp,
                httpExecutor = { _, _, _, _, _ ->
                    fetchEntered.countDown()
                    assertTrue(releaseFetch.await(5, TimeUnit.SECONDS))
                    200 to """{"data":[{"id":101,"title":"Stale Amp","gear":"amp","user":{"username":"alice"}}]}"""
                        .toByteArray()
                },
            )
            val rig = GuitarRigController(
                context = null,
                store = store,
                tone3000 = stubClient,
                ampEngine = fakeEngine,
                routeMonitor = fakeRoute,
                scope = scope,
                assetByteLoader = { null },
                fgsController = fakeFgs,
                ioDispatcher = Dispatchers.Unconfined,
                audioControlDispatcher = Dispatchers.Unconfined,
                routeDebounceMs = 0L,
                meterPollIntervalMs = 60_000L,
                inputEffectGuard = fakeEffectGuard,
                directUsbPort = fakeDirectUsb,
            )
            assertTrue(rig.uiState.value.tone3000SignedIn)

            val catalogJob = launch(Dispatchers.Default) {
                rig.fetchTone3000Catalog(
                    feed = Tone3000Feed.TRENDING,
                    query = "",
                    gear = Tone3000GearFilter.ALL,
                )
            }
            assertTrue(fetchEntered.await(5, TimeUnit.SECONDS))

            rig.signOutTone3000()
            assertFalse(rig.uiState.value.tone3000SignedIn)
            assertTrue(rig.uiState.value.tone3000Results.isEmpty())
            assertNull(rig.uiState.value.tone3000Error)

            releaseFetch.countDown()
            catalogJob.join()

            // Stale catalog response must not repopulate results or error after sign-out.
            assertFalse(rig.uiState.value.tone3000SignedIn)
            assertTrue(rig.uiState.value.tone3000Results.isEmpty())
            assertNull(rig.uiState.value.tone3000Error)
            assertFalse(rig.uiState.value.tone3000Loading)

            // Now verify 401 refresh auto-sign-out syncs tone3000SignedIn -> false in uiState.
            secrets.write("access_token", "expired_tok")
            secrets.write("refresh_token", "revoked_refresh")
            secrets.write("expires_at", "1.0")
            val failingClient = Tone3000Client(
                secrets = secrets,
                ioDispatcher = ioDisp,
                httpExecutor = { _, _, _, _, _ ->
                    401 to """{"error":"invalid_grant"}""".toByteArray()
                },
            )
            val rig2 = GuitarRigController(
                context = null,
                store = store,
                tone3000 = failingClient,
                ampEngine = fakeEngine,
                routeMonitor = fakeRoute,
                scope = scope,
                assetByteLoader = { null },
                fgsController = fakeFgs,
                ioDispatcher = Dispatchers.Unconfined,
                audioControlDispatcher = Dispatchers.Unconfined,
                routeDebounceMs = 0L,
                meterPollIntervalMs = 60_000L,
                inputEffectGuard = fakeEffectGuard,
                directUsbPort = fakeDirectUsb,
            )
            assertTrue(rig2.uiState.value.tone3000SignedIn)

            rig2.fetchTone3000Catalog(
                feed = Tone3000Feed.TRENDING,
                query = "",
                gear = Tone3000GearFilter.ALL,
            )
            assertFalse(rig2.uiState.value.tone3000SignedIn)
            assertFalse(failingClient.isSignedIn)
            assertTrue(rig2.uiState.value.tone3000Results.isEmpty())
            assertNotNull(rig2.uiState.value.tone3000Error)
        } finally {
            ioDisp.close()
            executor.shutdownNow()
        }
    }

    @Test
    fun experimentalDirectUsb_permissionRequiredAndNativeStartFailureAlsoSuppressRoutineReprobes() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1595,
            outputDeviceId = 1584,
            inputChannelCount = 1,
        )
        fakeDirectUsb.deviceInfo = DirectUsbDeviceInfo(
            deviceId = 4005,
            deviceName = "/dev/bus/usb/001/006",
            productName = "RODE AI-1",
            vendorId = 0x19f7,
            productId = 0x000a,
            hasPermission = false,
            audioInterfaceCount = 3,
        )

        val notices = mutableListOf<ToneNotice>()
        val collectJob = scope.launch { controller.notices.collect { notices.add(it) } }
        try {
            controller.updateIOSettings { it.copy(experimentalDirectUsb = true) }
            fakeDirectUsb.deliverPermissionResult(false)

            // 1. PermissionRequired fallback -> routine live controls keep AAudio intact without re-probing.
            controller.setLiveMonitor(true)
            assertFalse(controller.uiState.value.directUsbActive)
            assertEquals(1, fakeDirectUsb.openCount)
            assertEquals(1, fakeEngine.startStreamCount)

            controller.toggleRecordDI()
            controller.toggleRecordDI()
            controller.setAuditionMode(ToneAuditionMode.BUILT_IN_JROCK)
            assertEquals(1, fakeDirectUsb.openCount)
            assertEquals(1, fakeEngine.startStreamCount)

            // 2. Granting permission clears suppression and explicitly retries via forceRebuild=true;
            //    if native startDirectUsbAudioStream() fails, suppression engages again for that device.
            fakeEngine.directUsbFailReason = "Direct USB ISO start failed"
            fakeDirectUsb.deviceInfo = fakeDirectUsb.deviceInfo!!.copy(hasPermission = true)
            controller.requestDirectUsbPermission(4005)
            fakeDirectUsb.deliverPermissionResult(true)
            assertFalse(controller.uiState.value.directUsbActive)
            assertEquals(2, fakeDirectUsb.openCount)
            assertEquals(1, fakeEngine.startDirectUsbCount)
            assertEquals(2, fakeEngine.startStreamCount)
            assertEquals(1, notices.count { it is ToneNotice.DirectUsbFallback })

            // Routine controls after native start failure MUST NOT tear down AAudio or re-detach USB.
            controller.toggleRecordDI()
            controller.toggleRecordDI()
            controller.setAuditionMode(ToneAuditionMode.BUILT_IN_BLUES)
            assertEquals(2, fakeDirectUsb.openCount)
            assertEquals(1, fakeEngine.startDirectUsbCount)
            assertEquals(2, fakeEngine.startStreamCount)
            assertEquals(1, notices.count { it is ToneNotice.DirectUsbFallback })
        } finally {
            collectJob.cancel()
        }
    }

    @Test
    fun experimentalDirectUsb_fallbackSuppressionResetsOnSettingsToggleAndUsbRouteChange() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1595,
            outputDeviceId = 1584,
            inputChannelCount = 1,
        )
        fakeDirectUsb.deviceInfo = DirectUsbDeviceInfo(
            deviceId = 5001,
            deviceName = "/dev/bus/usb/001/007",
            productName = "RODE AI-1",
            vendorId = 0x19f7,
            productId = 0x000a,
            hasPermission = true,
            audioInterfaceCount = 3,
        )
        fakeDirectUsb.unavailableReason = "Temporary USB open failure"

        controller.updateIOSettings { it.copy(experimentalDirectUsb = true) }
        controller.setLiveMonitor(true)
        assertFalse(controller.uiState.value.directUsbActive)
        assertEquals(1, fakeDirectUsb.openCount)
        assertEquals(1, fakeEngine.startStreamCount)

        // Toggling experimentalDirectUsb off and back on resets suppression and retries Direct USB.
        fakeDirectUsb.unavailableReason = null
        controller.updateIOSettings { it.copy(experimentalDirectUsb = false) }
        controller.updateIOSettings { it.copy(experimentalDirectUsb = true) }
        assertTrue("Direct USB must retry after toggling setting off/on", controller.uiState.value.directUsbActive)
        assertEquals(2, fakeDirectUsb.openCount)
        assertEquals(1, fakeEngine.startDirectUsbCount)

        // Force another fallback, then swap USB interface (route change) -> suppression must reset.
        fakeDirectUsb.unavailableReason = "UAC2 device"
        controller.updateIOSettings { it.copy(bufferFrames = 128) } // forceRebuild=true
        assertFalse(controller.uiState.value.directUsbActive)
        assertEquals(3, fakeDirectUsb.openCount)

        fakeDirectUsb.unavailableReason = null
        fakeDirectUsb.deviceInfo = DirectUsbDeviceInfo(
            deviceId = 5002,
            deviceName = "/dev/bus/usb/001/008",
            productName = "RODE AI-1",
            vendorId = 0x19f7,
            productId = 0x000a,
            hasPermission = true,
            audioInterfaceCount = 3,
        )
        fakeRoute.currentSummary = fakeRoute.currentSummary.copy(inputDeviceId = 1605, outputDeviceId = 1604)
        controller.onSystemAudioRouteChanged()
        assertTrue("Direct USB must retry after USB route/device change", controller.uiState.value.directUsbActive)
        assertEquals(4, fakeDirectUsb.openCount)
        assertEquals(2, fakeEngine.startDirectUsbCount)
    }

    @Test
    fun experimentalDirectUsb_backingTrackYieldDoesNotSuppressReclaimWhenBackingPauses() {
        fakeFgs.permissionGranted = true
        fakeRoute.currentSummary = AudioRouteSummary(
            inputName = "USB-Audio - RODE AI-1",
            outputName = "USB-Audio - RODE AI-1",
            isUSBInterface = true,
            isWiredSafeOutput = true,
            isBuiltInSpeaker = false,
            inputDeviceId = 1595,
            outputDeviceId = 1584,
            inputChannelCount = 1,
        )
        fakeDirectUsb.deviceInfo = DirectUsbDeviceInfo(
            deviceId = 6001,
            deviceName = "/dev/bus/usb/001/009",
            productName = "RODE AI-1",
            vendorId = 0x19f7,
            productId = 0x000a,
            hasPermission = true,
            audioInterfaceCount = 3,
        )
        val playback = FakeGuitarPlaybackPort()
        controller.bindPlaybackPort(playback)
        controller.updateIOSettings { it.copy(experimentalDirectUsb = true) }
        controller.setLiveMonitor(true)
        assertTrue(controller.uiState.value.directUsbActive)
        assertEquals(1, fakeEngine.startDirectUsbCount)

        // Starting backing track yields Direct USB to AAudio SHARED (NOT a failure).
        playback.playbackSnapshot.value = PlaybackSnapshot(isPlaying = true)
        assertFalse(controller.uiState.value.directUsbActive)
        assertEquals(1, fakeEngine.startStreamCount)

        // Routine live control while backing is STILL playing keeps AAudio SHARED without rebuilding.
        controller.toggleRecordDI()
        assertEquals(1, fakeEngine.startStreamCount)
        assertEquals(1, fakeEngine.startDirectUsbCount)
        controller.toggleRecordDI()

        // Pausing backing track leaves device unsuppressed, so a subsequent engageLiveStream(forceRebuild=false)
        // reclaims Tier-0 Direct USB cleanly (no stuck-on-AAudio regression).
        playback.playbackSnapshot.value = PlaybackSnapshot(isPlaying = false)
        controller.setAuditionMode(ToneAuditionMode.BUILT_IN_JROCK)
        assertTrue(
            "Direct USB must be reclaimable once backing track pauses",
            controller.uiState.value.directUsbActive,
        )
        assertEquals(2, fakeEngine.startDirectUsbCount)
    }

    // MARK: - Fakes

    private class FakeAmpEnginePort : AmpEnginePort {
        override val isNativeAvailable: Boolean = true
        var running = false
        var disconnected = false
        var lastLiveInput = false
        var lastRequestedInputPreset = -1
        var lastInputFlags = -1
        var startStreamCount = 0
        var startDirectUsbCount = 0
        var directUsbActive = false
        var directUsbFailReason: String? = null
        var outputSharingExclusiveToReturn = false
        var streamSampleRate = 48_000
        var ampLoadCount = 0
        var pedalLoadCount = 0
        var irLoadCount = 0
        var auditionLoadCount = 0
        var lastBools = BooleanArray(NativeAmpBridge.BOOL_COUNT)
        var lastInts = IntArray(NativeAmpBridge.INT_COUNT)
        var lastFloats = FloatArray(NativeAmpBridge.FLOAT_COUNT)
        var telemetryToDrain = NativeAmpRenderTelemetry.empty()
        var metersToReturn = NativeAmpMeters.empty()

        override fun prepare(sampleRate: Double, maxBlockSize: Int) {}
        override fun reset() {}

        override fun startAudioStream(
            liveInput: Boolean,
            inputDeviceId: Int,
            outputDeviceId: Int,
            bufferFrames: Int,
            requestedInputChannels: Int,
            requestedInputPreset: Int,
            inputFlags: Int,
        ): NativeAudioStatus {
            running = true
            directUsbActive = false
            disconnected = false
            lastLiveInput = liveInput
            lastRequestedInputPreset = requestedInputPreset
            lastInputFlags = inputFlags
            startStreamCount++
            return getAudioStatus()
        }

        override fun startDirectUsbAudioStream(
            usbFd: Int,
            rawDescriptors: ByteArray,
            bufferFrames: Int,
            preferredSampleRate: Int,
        ): NativeAudioStatus {
            startDirectUsbCount++
            val fail = directUsbFailReason
            if (fail != null) {
                running = false
                directUsbActive = false
                return NativeAudioStatus.unavailable(fail)
            }
            running = true
            directUsbActive = true
            disconnected = false
            lastLiveInput = true
            return getAudioStatus()
        }

        override fun getDirectUsbDiagnostics(): String =
            if (directUsbActive) "vid=19f7 pid=000a uac=1 rateRc=(in:0,out:0)" else (directUsbFailReason ?: "")

        override fun stopAudioStream() {
            running = false
            directUsbActive = false
        }

        override fun isAudioStreamRunning(): Boolean = running
        override fun isAudioStreamDisconnected(): Boolean = disconnected

        override fun getAudioStatus(): NativeAudioStatus = NativeAudioStatus(
            running = running,
            liveInput = lastLiveInput,
            sampleRate = streamSampleRate,
            inputChannels = if (lastLiveInput) 2 else 0,
            inputBurstFrames = 64,
            outputBurstFrames = 64,
            inputBufferFrames = 128,
            outputBufferFrames = 128,
            inputSharingExclusive = true,
            outputSharingExclusive = outputSharingExclusiveToReturn,
            inputLowLatency = true,
            outputLowLatency = true,
            inputPresetActual = 9,
            inputXRuns = 0,
            outputXRuns = 0,
            ringUnderruns = 0,
            ringOverruns = 0,
            estimatedRoundTripLatencyMs = 4.2,
            errorCode = 0,
            errorMessage = "",
            inputDeviceIdActual = 1104,
            inputFormatActual = 3,
            inputHardwareFormat = 3,
            adpfActive = true,
            inputSessionId = if (lastLiveInput && !directUsbActive) 42 else 0,
            directUsbActive = directUsbActive,
            directUsbUacVersion = if (directUsbActive) 1 else 0,
            directUsbPacketsPerUrb = if (directUsbActive) 2 else 0,
            directUsbIsoErrors = 0,
        )

        override fun updateParametersPacked(bools: BooleanArray, ints: IntArray, floats: FloatArray) {
            lastBools = bools.copyOf()
            lastInts = ints.copyOf()
            lastFloats = floats.copyOf()
        }

        override fun loadAmpNamFile(path: String, stageCompensationDb: Float): NativeNamLoadResult {
            ampLoadCount++
            return NativeNamLoadResult(
                NativeNamModelInfo("SlimmableContainer", "0.5.4", 48_000.0, true, 12.0, true, intArrayOf(16), 8000),
                null,
            )
        }

        override fun loadAmpNamJsonBytes(utf8Bytes: ByteArray, stageCompensationDb: Float): NativeNamLoadResult =
            loadAmpNamFile("bytes", stageCompensationDb)

        override fun clearAmpNam() {}

        override fun loadPedalNamFile(path: String, stageCompensationDb: Float): NativeNamLoadResult {
            pedalLoadCount++
            return NativeNamLoadResult(
                NativeNamModelInfo("SlimmableContainer", "0.5.4", 48_000.0, false, 0.0, true, intArrayOf(16), 4000),
                null,
            )
        }

        override fun loadPedalNamJsonBytes(utf8Bytes: ByteArray, stageCompensationDb: Float): NativeNamLoadResult =
            loadPedalNamFile("bytes", stageCompensationDb)

        override fun clearPedalNam() {}
        override fun loadCabIrFile(path: String): String? { irLoadCount++; return null }
        override fun loadCabIrWavBytes(wavBytes: ByteArray): String? { irLoadCount++; return null }
        override fun loadCabIrSamples(samples: FloatArray): String? { irLoadCount++; return null }
        override fun clearCabIr() {}
        override fun loadAuditionSampleFile(sourceOrdinal: Int, path: String): String? { auditionLoadCount++; return null }
        override fun loadAuditionSampleWavBytes(sourceOrdinal: Int, wavBytes: ByteArray): String? { auditionLoadCount++; return null }
        override fun clearSpaceTails() {}
        override fun collectGarbage() {}
        override fun clearRecordedDI() {}
        override fun readMeters(resetClip: Boolean): NativeAmpMeters = metersToReturn
        override fun computeTunerReading(): NativeTunerReading = NativeTunerReading.empty()
        override fun drainRenderTelemetry(): NativeAmpRenderTelemetry {
            val out = telemetryToDrain
            telemetryToDrain = NativeAmpRenderTelemetry.empty().copy(lifetimeCallbacks = out.lifetimeCallbacks)
            return out
        }
        override fun peekRenderTelemetry(): NativeAmpRenderTelemetry = telemetryToDrain
        override fun resetRenderTelemetry() { telemetryToDrain = NativeAmpRenderTelemetry.empty() }
        override fun processOffline(inL: FloatArray?, inR: FloatArray?, outL: FloatArray, outR: FloatArray, frameCount: Int) {}
        override fun close() { running = false }
    }

    private class FakeAudioRouteMonitorPort : AudioRouteMonitorPort {
        var currentSummary: AudioRouteSummary = AudioRouteSummary.DISCONNECTED
        override fun queryRoute(status: NativeAudioStatus?): AudioRouteQueryResult =
            AudioRouteQueryResult(currentSummary, null)

        override fun startMonitoring(onRouteChanged: () -> Unit) {}
        override fun stopMonitoring() {}
    }

    private class FakeInputEffectGuard : InputEffectGuardPort {
        val attachedSessions = mutableListOf<Int>()
        var releaseCount = 0

        override fun attachAndDisable(sessionId: Int): String {
            attachedSessions.add(sessionId)
            return "sid=$sessionId agc=off(was=on)"
        }

        override fun release() {
            releaseCount++
        }

        override fun describeActiveRecording(sessionId: Int): String =
            "n=1 sid=$sessionId src=UNPROC(cli=UNPROC) dev=\"RODE AI-1\"(id=1104,type=11) fmt=I24/48000/ch1 fx=[none] cliFx=[none]"
    }

    private class FakeGuitarFgsPort : GuitarFgsPort {
        override var isRunning: Boolean = false
        var permissionGranted: Boolean = false
        override fun hasRecordAudioPermission(): Boolean = permissionGranted
        override fun startIfAllowed(): Boolean {
            if (!permissionGranted) return false
            isRunning = true
            return true
        }
        override fun stop() {
            isRunning = false
        }
    }

    private class FakeGuitarPlaybackPort : GuitarPlaybackPort {
        override val playbackSnapshot = MutableStateFlow(PlaybackSnapshot())
        override val practiceState = MutableStateFlow(PracticeState(itemId = -1L))
        override val isPracticeModeActive = MutableStateFlow(false)
        var lastSeekMs: Long? = null
        var lastBackingVolume: Float? = null
        var lastSyncedSections: List<SongToneSection> = emptyList()
        var sectionsProvider: ((String) -> List<SongToneSection>)? = null

        override fun seekTo(positionMs: Long) {
            lastSeekMs = positionMs
            playbackSnapshot.value = playbackSnapshot.value.copy(positionMs = positionMs)
        }

        override fun setTonePresetId(presetId: String?) {
            practiceState.value = practiceState.value.copy(tonePresetId = presetId)
        }

        override fun setBackingVolume(gain: Float) {
            lastBackingVolume = gain
        }

        override fun setPreferredAudioDevice(device: AudioDeviceInfo?) {}

        override fun syncPracticeLoop(sections: List<SongToneSection>, positionMs: Long, durationMs: Long) {
            lastSyncedSections = sections
        }

        override fun registerSectionsProvider(provider: ((trackId: String) -> List<SongToneSection>)?) {
            sectionsProvider = provider
        }
    }

    private class FakeDirectUsbAudioPort : DirectUsbAudioPort {
        var deviceInfo: DirectUsbDeviceInfo? = null
        var unavailableReason: String? = null
        var unavailableDetachedKernel: Boolean = false
        var openCount = 0
        var permissionRequestCount = 0
        var closeCount = 0
        private var pendingPermissionCb: ((Boolean) -> Unit)? = null
        private var detachCb: ((Int) -> Unit)? = null

        override fun findAudioDevice(preferredNameHint: String?): DirectUsbDeviceInfo? = deviceInfo

        override fun openForDirectAudio(preferredNameHint: String?): DirectUsbOpenResult {
            openCount++
            val info = deviceInfo ?: return DirectUsbOpenResult.Unavailable("No USB device")
            if (!info.hasPermission) return DirectUsbOpenResult.PermissionRequired(info)
            val fail = unavailableReason
            if (fail != null) {
                return DirectUsbOpenResult.Unavailable(
                    reason = fail,
                    device = info,
                    detachedKernel = unavailableDetachedKernel,
                )
            }
            return DirectUsbOpenResult.Opened(
                object : DirectUsbConnectionHandle {
                    override val fd: Int = 99
                    override val rawDescriptors: ByteArray = ByteArray(32)
                    override val device: DirectUsbDeviceInfo = info
                    override val claimedInterfacesSummary: String = "if0(sc=1):ok,if1(sc=2):ok,if2(sc=2):ok"
                    override fun close() {
                        closeCount++
                    }
                },
            )
        }

        override fun requestPermission(deviceId: Int, onResult: (granted: Boolean) -> Unit) {
            permissionRequestCount++
            pendingPermissionCb = onResult
        }

        fun deliverPermissionResult(granted: Boolean) {
            val cb = pendingPermissionCb
            pendingPermissionCb = null
            cb?.invoke(granted)
        }

        override fun startDetachMonitoring(onDetached: (deviceId: Int) -> Unit) {
            detachCb = onDetached
        }

        override fun stopDetachMonitoring() {
            detachCb = null
        }

        fun fireDetached(deviceId: Int) {
            detachCb?.invoke(deviceId)
        }
    }
}

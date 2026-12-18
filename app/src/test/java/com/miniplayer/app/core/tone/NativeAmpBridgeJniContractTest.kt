package com.miniplayer.app.core.tone

import java.io.File
import java.lang.reflect.Method
import java.lang.reflect.Modifier
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Source-level JNI contract guard between [NativeAmpBridge] (Kotlin) and
 * `app/src/main/cpp/JniAmpBridge.cc` / `AmpSignalChain.h` (C++).
 *
 * The native library cannot be loaded on the JVM, so a mismatch here would otherwise only surface
 * on-device as `UnsatisfiedLinkError` / `NoSuchMethodError` / silently swapped DSP parameters.
 */
class NativeAmpBridgeJniContractTest {

    private val cppDir: File by lazy {
        listOf(File("src/main/cpp"), File("app/src/main/cpp"))
            .firstOrNull { File(it, "JniAmpBridge.cc").isFile }
            ?: error("Could not locate src/main/cpp from cwd=${File(".").absolutePath}")
    }

    private val jniSource: String by lazy {
        File(cppDir, "JniAmpBridge.cc").readText().replace(Regex("/\\*.*?\\*/", RegexOption.DOT_MATCHES_ALL), "")
    }

    private val chainHeader: String by lazy { File(cppDir, "AmpSignalChain.h").readText() }

    private data class NativeSig(val isStatic: Boolean, val params: String, val ret: String)

    private fun jniTypeDescriptor(type: String): String = when (type) {
        "void" -> "V"
        "jboolean" -> "Z"
        "jint" -> "I"
        "jlong" -> "J"
        "jfloat" -> "F"
        "jdouble" -> "D"
        "jstring" -> "Ljava/lang/String;"
        "jbyteArray" -> "[B"
        "jintArray" -> "[I"
        "jfloatArray" -> "[F"
        "jbooleanArray" -> "[Z"
        "jobject" -> "L*;" // any non-String reference type (checked separately)
        else -> error("Unmapped JNI type '$type'")
    }

    private fun javaDescriptor(c: Class<*>): String = when {
        c == Void.TYPE -> "V"
        c == java.lang.Boolean.TYPE -> "Z"
        c == Integer.TYPE -> "I"
        c == java.lang.Long.TYPE -> "J"
        c == java.lang.Float.TYPE -> "F"
        c == java.lang.Double.TYPE -> "D"
        c.isArray -> c.name.replace('.', '/')
        else -> "L${c.name.replace('.', '/')};"
    }

    /** Parses every `AMP_JNI(ret, name)(JNIEnv*, jclass|jobject, ...)` definition. */
    private fun parseCppNatives(): Map<String, NativeSig> {
        val re = Regex("""AMP_JNI\(\s*(\w+)\s*,\s*(\w+)\s*\)\s*\(([^)]*)\)""")
        val out = LinkedHashMap<String, NativeSig>()
        for (m in re.findAll(jniSource)) {
            val (ret, name, rawParams) = m.destructured
            val params = rawParams.split(',').map { it.trim() }.filter { it.isNotEmpty() }
            assertTrue("$name: first JNI param must be JNIEnv*", params[0].startsWith("JNIEnv"))
            val receiver = params[1].substringBefore(' ').trim()
            assertTrue("$name: receiver must be jclass/jobject, got $receiver", receiver == "jclass" || receiver == "jobject")
            val desc = params.drop(2).joinToString("") { p -> jniTypeDescriptor(p.substringBefore(' ').trim()) }
            assertFalse("Duplicate native definition $name", out.containsKey(name))
            out[name] = NativeSig(isStatic = receiver == "jclass", params = desc, ret = jniTypeDescriptor(ret))
        }
        return out
    }

    @Test
    fun everyKotlinNativeMethodHasMatchingCppDefinitionAndDescriptor() {
        val cpp = parseCppNatives()
        val kotlinNatives: List<Method> = NativeAmpBridge::class.java.declaredMethods
            .filter { Modifier.isNative(it.modifiers) }
        assertEquals(
            "Kotlin native method set must equal C++ AMP_JNI set",
            cpp.keys.toSortedSet(),
            kotlinNatives.map { it.name }.toSortedSet(),
        )
        assertEquals("No JNI overloading allowed (short-name linkage)", kotlinNatives.size, cpp.size)

        val resultClasses = setOf(
            NativeNamLoadResult::class.java,
            NativeAmpMeters::class.java,
            NativeTunerReading::class.java,
            NativeAudioStatus::class.java,
            NativeAmpRenderTelemetry::class.java,
        )
        for (m in kotlinNatives) {
            val sig = cpp.getValue(m.name)
            assertEquals("${m.name}: static-ness (jclass vs jobject)", sig.isStatic, Modifier.isStatic(m.modifiers))
            val ktParams = m.parameterTypes.joinToString("") { javaDescriptor(it) }
            assertEquals("${m.name}: parameter descriptor", sig.params, ktParams)
            if (sig.ret == "L*;") {
                assertTrue(
                    "${m.name}: jobject return must be a JNI-constructed result class, got ${m.returnType}",
                    m.returnType in resultClasses,
                )
            } else {
                assertEquals("${m.name}: return descriptor", sig.ret, javaDescriptor(m.returnType))
            }
        }
    }

    @Test
    fun cppResultConstructorDescriptorsExistOnKotlinDataClasses() {
        val classes = mapOf(
            "kNamInfo" to NativeNamModelInfo::class.java,
            "kNamResult" to NativeNamLoadResult::class.java,
            "kMeters" to NativeAmpMeters::class.java,
            "kTuner" to NativeTunerReading::class.java,
            "kStatus" to NativeAudioStatus::class.java,
            "kTelemetry" to NativeAmpRenderTelemetry::class.java,
        )
        for ((prefix, cls) in classes) {
            val classMatch = Regex("""${prefix}Class\s*=\s*"([^"]+)"""").find(jniSource)
                ?: error("Missing ${prefix}Class in JniAmpBridge.cc")
            assertEquals("$prefix class name", cls.name.replace('.', '/'), classMatch.groupValues[1])

            val ctorMatch = Regex("""${prefix}Ctor\s*=\s*"([^"]+)"""", RegexOption.DOT_MATCHES_ALL).find(jniSource)
                ?: Regex("""${prefix}Ctor\s*=\s*\n\s*"([^"]+)"""").find(jniSource)
                ?: error("Missing ${prefix}Ctor in JniAmpBridge.cc")
            val wanted = ctorMatch.groupValues[1]
            val available = cls.declaredConstructors
                .filter { Modifier.isPublic(it.modifiers) }
                .map { c -> "(" + c.parameterTypes.joinToString("") { javaDescriptor(it) } + ")V" }
            assertTrue("$prefix ctor $wanted not found on ${cls.simpleName}; have $available", wanted in available)
        }
    }

    private fun parseCppEnum(source: String, enumHeader: String): Map<String, Int> {
        val body = Regex("""$enumHeader[^{]*\{([^}]*)\}""").find(source)?.groupValues?.get(1)
            ?: error("enum '$enumHeader' not found")
        return Regex("""(\w+)\s*=\s*(\d+)""").findAll(body)
            .associate { it.groupValues[1] to it.groupValues[2].toInt() }
    }

    @Test
    fun packedParameterIndicesMatchCppOneToOne() {
        assertEquals(15, Regex("""kBoolCount\s*=\s*(\d+)""").find(jniSource)!!.groupValues[1].toInt())
        assertEquals(3, Regex("""kIntCount\s*=\s*(\d+)""").find(jniSource)!!.groupValues[1].toInt())
        assertEquals(32, Regex("""kFloatCount\s*=\s*(\d+)""").find(jniSource)!!.groupValues[1].toInt())
        assertEquals(15, NativeAmpBridge.BOOL_COUNT)
        assertEquals(3, NativeAmpBridge.INT_COUNT)
        assertEquals(32, NativeAmpBridge.FLOAT_COUNT)

        val engineHeader = File(cppDir, "AndroidAudioEngine.h").readText()
        assertTrue(
            "AndroidAudioEngine.h must define kInputFlagPreferHighRes = 1 << 0",
            engineHeader.contains("kInputFlagPreferHighRes = 1 << 0"),
        )
        assertTrue(
            "AndroidAudioEngine.h must define kInputFlagUnprocessedUnsupported = 1 << 1",
            engineHeader.contains("kInputFlagUnprocessedUnsupported = 1 << 1"),
        )
        assertTrue(
            "AndroidAudioEngine.h must define kInputFlagUsbDevice = 1 << 2",
            engineHeader.contains("kInputFlagUsbDevice = 1 << 2"),
        )
        assertTrue(
            "AndroidAudioEngine.h must define kInputFlagAllowExclusiveOutput = 1 << 3",
            engineHeader.contains("kInputFlagAllowExclusiveOutput = 1 << 3"),
        )
        assertEquals(1, NativeAmpBridge.INPUT_FLAG_PREFER_HIGH_RES)
        assertEquals(2, NativeAmpBridge.INPUT_FLAG_UNPROCESSED_UNSUPPORTED)
        assertEquals(4, NativeAmpBridge.INPUT_FLAG_USB_DEVICE)
        assertEquals(8, NativeAmpBridge.INPUT_FLAG_ALLOW_EXCLUSIVE_OUTPUT)

        val kotlinConsts: Map<String, Int> = NativeAmpBridge.Companion::class.java.declaredFields
            .plus(NativeAmpBridge::class.java.declaredFields)
            .filter { Modifier.isStatic(it.modifiers) && it.type == Integer.TYPE }
            .filter { it.name.matches(Regex("[BIF]_[A-Z0-9_]+")) }
            .associate { f -> f.isAccessible = true; f.name to f.getInt(null) }

        for ((enumName, expectedSize) in listOf("BoolIdx" to 15, "IntIdx" to 3, "FloatIdx" to 32)) {
            val cpp = parseCppEnum(jniSource, "enum $enumName")
            assertEquals("$enumName size", expectedSize, cpp.size)
            assertEquals("$enumName indices are dense 0..${expectedSize - 1}", (0 until expectedSize).toSet(), cpp.values.toSet())
            for ((name, idx) in cpp) {
                assertEquals("Kotlin $name must equal C++ $enumName::$name", idx, kotlinConsts[name])
            }
        }
        val allCpp = listOf("BoolIdx", "IntIdx", "FloatIdx").flatMap { parseCppEnum(jniSource, "enum $it").keys }.toSet()
        assertEquals("No orphan Kotlin index constants", allCpp, kotlinConsts.keys)
    }

    @Test
    fun kotlinEnumDspOrdinalsMatchAmpSignalChainEnums() {
        val drive = parseCppEnum(chainHeader, "enum class DriveMode")
        assertEquals(drive.getValue("BuiltInTS808"), ToneDriveMode.BUILT_IN_TS808.dspOrdinal)
        assertEquals(drive.getValue("BuiltInCleanBoost"), ToneDriveMode.BUILT_IN_CLEAN_BOOST.dspOrdinal)
        assertEquals(drive.getValue("PedalNam"), ToneDriveMode.PEDAL_NAM.dspOrdinal)
        assertEquals(drive.getValue("BuiltInBD2"), ToneDriveMode.BUILT_IN_BD2.dspOrdinal)
        assertEquals(drive.getValue("BuiltInRAT"), ToneDriveMode.BUILT_IN_RAT.dspOrdinal)
        assertEquals(drive.size, ToneDriveMode.entries.size)

        val audition = parseCppEnum(chainHeader, "enum class AuditionSource")
        assertEquals(audition.getValue("LiveInput"), ToneAuditionMode.LIVE_INPUT.dspOrdinal)
        assertEquals(audition.getValue("BuiltInJRock"), ToneAuditionMode.BUILT_IN_JROCK.dspOrdinal)
        assertEquals(audition.getValue("BuiltInBlues"), ToneAuditionMode.BUILT_IN_BLUES.dspOrdinal)
        assertEquals(audition.getValue("BuiltInClean"), ToneAuditionMode.BUILT_IN_CLEAN.dspOrdinal)
        assertEquals(audition.getValue("RecordedDI"), ToneAuditionMode.RECORDED_DI.dspOrdinal)
        assertEquals(audition.getValue("BuiltInLead"), ToneAuditionMode.BUILT_IN_LEAD.dspOrdinal)
        assertEquals(audition.size, ToneAuditionMode.entries.size)

        val channel = parseCppEnum(chainHeader, "enum class InputChannelMode")
        assertEquals(mapOf("Channel1" to 0, "Channel2" to 1, "StereoSum" to 2), channel)
    }

    @Test
    fun everyPresetFieldLandsInItsOwnPackedSlot() {
        // Distinct sentinel per float field so any swapped/duplicated index is detected.
        val p = TonePreset(
            gateThresholdDb = -41f, gateReleaseMs = 123f,
            driveAmount = 0.11f, driveTone = 0.22f, driveLevelDb = 3.3f,
            pedalNamInputDb = 4.4f, pedalNamMix = 0.55f, pedalNamTone = 0.66f,
            ampInputTrimDb = 7.7f, ampOutputDb = -8.8f, ampSlimRatio = 0.77f,
            cabHpfHz = 99f, cabLpfHz = 7777f, cabLevelDb = -1.1f,
            eqBassDb = 1.25f, eqMidDb = -2.25f, eqTrebleDb = 3.25f, eqPresenceDb = -4.25f,
            compThresholdDb = -21f, compRatio = 4.5f,
            delaySyncBpm = false, delayTimeMs = 321f, delayFeedback = 0.37f, delayToneHz = 3333f, delayMix = 0.19f,
            reverbDecay = 0.61f, reverbDamping = 0.39f, reverbMix = 0.23f,
            gateEnabled = true, driveEnabled = false, ampEnabled = true, cabEnabled = false, cabSteepLpf = true,
            eqEnabled = false, compEnabled = true, spaceEnabled = false, delayEnabled = true, delayPingPong = false,
            reverbEnabled = true, driveMode = ToneDriveMode.BUILT_IN_RAT,
        )
        val io = ToneIOSettings(inputChannel = 2, interfaceDbu = 13.5f, calibrateToModel = true, inputGainDb = 5.5f, guitarMixLevel = 1.33f)
        val packed = p.toPackedParameters(
            io = io, monitorEnabled = false, tunerMute = true, auditionMode = ToneAuditionMode.BUILT_IN_LEAD,
            recordDI = true, trackBpm = 140.0, sectionLevelOffsetDb = -6.5f, sectionPan = 0.75f,
        )
        val f = packed.floats
        val expectedFloats = mapOf(
            NativeAmpBridge.F_INTERFACE_DBU to 13.5f, NativeAmpBridge.F_INPUT_GAIN_DB to 5.5f,
            NativeAmpBridge.F_MASTER_GAIN_LINEAR to 1.33f, NativeAmpBridge.F_GATE_THRESHOLD_DB to -41f,
            NativeAmpBridge.F_GATE_RELEASE_MS to 123f, NativeAmpBridge.F_DRIVE_AMOUNT to 0.11f,
            NativeAmpBridge.F_DRIVE_TONE to 0.22f, NativeAmpBridge.F_DRIVE_LEVEL_DB to 3.3f,
            NativeAmpBridge.F_PEDAL_NAM_INPUT_DB to 4.4f, NativeAmpBridge.F_PEDAL_NAM_MIX to 0.55f,
            NativeAmpBridge.F_PEDAL_NAM_TONE to 0.66f, NativeAmpBridge.F_AMP_INPUT_TRIM_DB to 7.7f,
            NativeAmpBridge.F_AMP_OUTPUT_DB to -8.8f, NativeAmpBridge.F_AMP_SLIM_RATIO to 0.77f,
            NativeAmpBridge.F_CAB_HPF_HZ to 99f, NativeAmpBridge.F_CAB_LPF_HZ to 7777f,
            NativeAmpBridge.F_CAB_LEVEL_DB to -1.1f, NativeAmpBridge.F_EQ_BASS_DB to 1.25f,
            NativeAmpBridge.F_EQ_MID_DB to -2.25f, NativeAmpBridge.F_EQ_TREBLE_DB to 3.25f,
            NativeAmpBridge.F_EQ_PRESENCE_DB to -4.25f, NativeAmpBridge.F_COMP_THRESHOLD_DB to -21f,
            NativeAmpBridge.F_COMP_RATIO to 4.5f, NativeAmpBridge.F_DELAY_TIME_MS to 321f,
            NativeAmpBridge.F_DELAY_FEEDBACK to 0.37f, NativeAmpBridge.F_DELAY_TONE_HZ to 3333f,
            NativeAmpBridge.F_DELAY_MIX to 0.19f, NativeAmpBridge.F_REVERB_DECAY to 0.61f,
            NativeAmpBridge.F_REVERB_DAMPING to 0.39f, NativeAmpBridge.F_REVERB_MIX to 0.23f,
            NativeAmpBridge.F_SECTION_LEVEL_OFFSET_DB to -6.5f, NativeAmpBridge.F_SECTION_PAN to 0.75f,
        )
        assertEquals("all 32 float slots covered", NativeAmpBridge.FLOAT_COUNT, expectedFloats.size)
        for ((idx, v) in expectedFloats) assertEquals("float slot $idx", v, f[idx], 1e-6f)

        val b = packed.bools
        val expectedBools = mapOf(
            NativeAmpBridge.B_MONITOR_ENABLED to false, NativeAmpBridge.B_TUNER_MUTE to true,
            NativeAmpBridge.B_CALIBRATE_TO_MODEL to true, NativeAmpBridge.B_RECORD_DI to true,
            NativeAmpBridge.B_GATE_ENABLED to true, NativeAmpBridge.B_DRIVE_ENABLED to false,
            NativeAmpBridge.B_AMP_ENABLED to true, NativeAmpBridge.B_CAB_ENABLED to false,
            NativeAmpBridge.B_CAB_STEEP_LPF to true, NativeAmpBridge.B_EQ_ENABLED to false,
            NativeAmpBridge.B_COMP_ENABLED to true, NativeAmpBridge.B_SPACE_ENABLED to false,
            NativeAmpBridge.B_DELAY_ENABLED to true, NativeAmpBridge.B_DELAY_PING_PONG to false,
            NativeAmpBridge.B_REVERB_ENABLED to true,
        )
        assertEquals("all 15 bool slots covered", NativeAmpBridge.BOOL_COUNT, expectedBools.size)
        for ((idx, v) in expectedBools) assertEquals("bool slot $idx", v, b[idx])

        assertEquals(2, packed.ints[NativeAmpBridge.I_INPUT_CHANNEL])
        assertEquals(4, packed.ints[NativeAmpBridge.I_DRIVE_MODE]) // RAT
        assertEquals(5, packed.ints[NativeAmpBridge.I_AUDITION_SOURCE]) // Lead
    }
}

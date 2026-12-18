# Keep Media3 and kotlinx.serialization metadata
-keep class com.miniplayer.app.** { *; }

# Native Amp Studio JNI bridge (libminiplayer_amp.so): keep the bridge, every
# native method, and all result classes constructed from C++ via <init>.
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}
-keep class com.miniplayer.app.core.tone.NativeAmpBridge { *; }
-keep class com.miniplayer.app.core.tone.NativeAmpBridge$Companion { *; }
-keep class com.miniplayer.app.core.tone.NativeNamLoadResult { *; }
-keep class com.miniplayer.app.core.tone.NativeNamModelInfo { *; }
-keep class com.miniplayer.app.core.tone.NativeAmpMeters { *; }
-keep class com.miniplayer.app.core.tone.NativeTunerReading { *; }
-keep class com.miniplayer.app.core.tone.NativeAudioStatus { *; }
-keep class com.miniplayer.app.core.tone.NativeAmpRenderTelemetry { *; }

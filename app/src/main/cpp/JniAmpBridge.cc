// JNI bridge for com.miniplayer.app.core.tone.NativeAmpBridge (see
// amp_android_plan.md Section 3.1). Every exported symbol, JNI signature and
// packed parameter index here must match NativeAmpBridge.kt verbatim.

#include <jni.h>

#include <android/log.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_set>
#include <vector>

#include "AmpSignalChain.h"
#include "AndroidAudioEngine.h"
#include "DirectUsbAudioEngine.h"
#include "NamModelEngine.h"

#define AMP_JNI_TAG "MiniPlayerAmpJni"
#define AMP_JNI_LOGW(...) __android_log_print(ANDROID_LOG_WARN, AMP_JNI_TAG, __VA_ARGS__)

using miniplayer::amp::AmpChainParams;
using miniplayer::amp::AmpMetersSnapshot;
using miniplayer::amp::AmpRenderTelemetrySnapshot;
using miniplayer::amp::AmpSignalChain;
using miniplayer::amp::AndroidAudioEngine;
using miniplayer::amp::AndroidAudioStatus;
using miniplayer::amp::DirectUsbAudioEngine;
using miniplayer::amp::AuditionSource;
using miniplayer::amp::DriveMode;
using miniplayer::amp::InputChannelMode;
using miniplayer::amp::IrCabinetConvolver;
using miniplayer::amp::NamMetadata;
using miniplayer::amp::NamModel;
using miniplayer::amp::TunerReading;

namespace {

// Packed parameter contract (NativeAmpBridge companion constants).
constexpr jsize kBoolCount = 15;
constexpr jsize kIntCount = 3;
constexpr jsize kFloatCount = 32;

enum BoolIdx : int {
  B_MONITOR_ENABLED = 0,
  B_TUNER_MUTE = 1,
  B_CALIBRATE_TO_MODEL = 2,
  B_RECORD_DI = 3,
  B_GATE_ENABLED = 4,
  B_DRIVE_ENABLED = 5,
  B_AMP_ENABLED = 6,
  B_CAB_ENABLED = 7,
  B_CAB_STEEP_LPF = 8,
  B_EQ_ENABLED = 9,
  B_COMP_ENABLED = 10,
  B_SPACE_ENABLED = 11,
  B_DELAY_ENABLED = 12,
  B_DELAY_PING_PONG = 13,
  B_REVERB_ENABLED = 14,
};

enum IntIdx : int {
  I_INPUT_CHANNEL = 0,
  I_DRIVE_MODE = 1,
  I_AUDITION_SOURCE = 2,
};

enum FloatIdx : int {
  F_INTERFACE_DBU = 0,
  F_INPUT_GAIN_DB = 1,
  F_MASTER_GAIN_LINEAR = 2,
  F_GATE_THRESHOLD_DB = 3,
  F_GATE_RELEASE_MS = 4,
  F_DRIVE_AMOUNT = 5,
  F_DRIVE_TONE = 6,
  F_DRIVE_LEVEL_DB = 7,
  F_PEDAL_NAM_INPUT_DB = 8,
  F_PEDAL_NAM_MIX = 9,
  F_PEDAL_NAM_TONE = 10,
  F_AMP_INPUT_TRIM_DB = 11,
  F_AMP_OUTPUT_DB = 12,
  F_AMP_SLIM_RATIO = 13,
  F_CAB_HPF_HZ = 14,
  F_CAB_LPF_HZ = 15,
  F_CAB_LEVEL_DB = 16,
  F_EQ_BASS_DB = 17,
  F_EQ_MID_DB = 18,
  F_EQ_TREBLE_DB = 19,
  F_EQ_PRESENCE_DB = 20,
  F_COMP_THRESHOLD_DB = 21,
  F_COMP_RATIO = 22,
  F_DELAY_TIME_MS = 23,
  F_DELAY_FEEDBACK = 24,
  F_DELAY_TONE_HZ = 25,
  F_DELAY_MIX = 26,
  F_REVERB_DECAY = 27,
  F_REVERB_DAMPING = 28,
  F_REVERB_MIX = 29,
  F_SECTION_LEVEL_OFFSET_DB = 30,
  F_SECTION_PAN = 31,
};

// MARK: - Native handle registry (guards destroy() against concurrent calls)

struct AmpHandle {
  AmpHandle(double sr, int maxBlock)
      : chain(sr, maxBlock), engine(&chain), usbEngine(&chain) {}
  AmpSignalChain chain;
  AndroidAudioEngine engine;
  DirectUsbAudioEngine usbEngine;
  std::atomic<bool> usingDirectUsb{false};
  std::atomic<int> activeCalls{0};
};

std::mutex& registryMutex() {
  static std::mutex m;
  return m;
}

std::unordered_set<AmpHandle*>& registry() {
  static std::unordered_set<AmpHandle*> r;
  return r;
}

/// Pins a live handle for the duration of a JNI call. A destroyed or unknown
/// handle resolves to nullptr so late callers become safe no-ops.
class HandleRef {
 public:
  explicit HandleRef(jlong value) {
    auto* h = reinterpret_cast<AmpHandle*>(static_cast<intptr_t>(value));
    if (h == nullptr) return;
    std::lock_guard<std::mutex> lock(registryMutex());
    if (registry().count(h) != 0) {
      h->activeCalls.fetch_add(1, std::memory_order_acq_rel);
      h_ = h;
    }
  }
  ~HandleRef() {
    if (h_) h_->activeCalls.fetch_sub(1, std::memory_order_acq_rel);
  }
  HandleRef(const HandleRef&) = delete;
  HandleRef& operator=(const HandleRef&) = delete;
  AmpHandle* operator->() const { return h_; }
  explicit operator bool() const { return h_ != nullptr; }

 private:
  AmpHandle* h_ = nullptr;
};

// MARK: - UTF-8 <-> UTF-16 (avoid Modified-UTF-8 pitfalls of NewStringUTF)

jstring toJString(JNIEnv* env, const std::string& s) {
  std::u16string out;
  out.reserve(s.size());
  size_t i = 0;
  const size_t n = s.size();
  while (i < n) {
    const auto c = static_cast<unsigned char>(s[i]);
    uint32_t cp = 0xFFFD;
    size_t len = 1;
    if (c < 0x80) {
      cp = c;
    } else if ((c >> 5) == 0x6 && i + 1 < n) {
      cp = ((c & 0x1Fu) << 6) | (static_cast<unsigned char>(s[i + 1]) & 0x3Fu);
      len = 2;
    } else if ((c >> 4) == 0xE && i + 2 < n) {
      cp = ((c & 0x0Fu) << 12) |
           ((static_cast<unsigned char>(s[i + 1]) & 0x3Fu) << 6) |
           (static_cast<unsigned char>(s[i + 2]) & 0x3Fu);
      len = 3;
    } else if ((c >> 3) == 0x1E && i + 3 < n) {
      cp = ((c & 0x07u) << 18) |
           ((static_cast<unsigned char>(s[i + 1]) & 0x3Fu) << 12) |
           ((static_cast<unsigned char>(s[i + 2]) & 0x3Fu) << 6) |
           (static_cast<unsigned char>(s[i + 3]) & 0x3Fu);
      len = 4;
    }
    if (cp >= 0x10000 && cp <= 0x10FFFF) {
      cp -= 0x10000;
      out.push_back(static_cast<char16_t>(0xD800 + (cp >> 10)));
      out.push_back(static_cast<char16_t>(0xDC00 + (cp & 0x3FF)));
    } else {
      out.push_back(static_cast<char16_t>(cp > 0x10FFFF ? 0xFFFD : cp));
    }
    i += len;
  }
  return env->NewString(reinterpret_cast<const jchar*>(out.data()),
                        static_cast<jsize>(out.size()));
}

std::string fromJString(JNIEnv* env, jstring js) {
  std::string out;
  if (js == nullptr) return out;
  const jsize len = env->GetStringLength(js);
  const jchar* chars = env->GetStringChars(js, nullptr);
  if (chars == nullptr) return out;
  out.reserve(static_cast<size_t>(len));
  for (jsize i = 0; i < len; ++i) {
    uint32_t cp = chars[i];
    if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < len && chars[i + 1] >= 0xDC00 &&
        chars[i + 1] <= 0xDFFF) {
      cp = 0x10000 + ((cp - 0xD800) << 10) + (chars[i + 1] - 0xDC00);
      ++i;
    } else if (cp >= 0xD800 && cp <= 0xDFFF) {
      cp = 0xFFFD;
    }
    if (cp < 0x80) {
      out.push_back(static_cast<char>(cp));
    } else if (cp < 0x800) {
      out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
      out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
      out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
  }
  env->ReleaseStringChars(js, chars);
  return out;
}

std::vector<uint8_t> byteArray(JNIEnv* env, jbyteArray arr) {
  std::vector<uint8_t> out;
  if (arr == nullptr) return out;
  const jsize len = env->GetArrayLength(arr);
  out.resize(static_cast<size_t>(len));
  if (len > 0) {
    env->GetByteArrayRegion(arr, 0, len, reinterpret_cast<jbyte*>(out.data()));
  }
  return out;
}

std::vector<float> floatArray(JNIEnv* env, jfloatArray arr) {
  std::vector<float> out;
  if (arr == nullptr) return out;
  const jsize len = env->GetArrayLength(arr);
  out.resize(static_cast<size_t>(len));
  if (len > 0) env->GetFloatArrayRegion(arr, 0, len, out.data());
  return out;
}

// MARK: - Cached result classes / constructors

constexpr const char* kNamInfoClass = "com/miniplayer/app/core/tone/NativeNamModelInfo";
constexpr const char* kNamResultClass = "com/miniplayer/app/core/tone/NativeNamLoadResult";
constexpr const char* kMetersClass = "com/miniplayer/app/core/tone/NativeAmpMeters";
constexpr const char* kTunerClass = "com/miniplayer/app/core/tone/NativeTunerReading";
constexpr const char* kStatusClass = "com/miniplayer/app/core/tone/NativeAudioStatus";
constexpr const char* kTelemetryClass = "com/miniplayer/app/core/tone/NativeAmpRenderTelemetry";

constexpr const char* kNamInfoCtor = "(Ljava/lang/String;Ljava/lang/String;DZDZ[II)V";
constexpr const char* kNamResultCtor =
    "(Lcom/miniplayer/app/core/tone/NativeNamModelInfo;Ljava/lang/String;)V";
constexpr const char* kMetersCtor = "(FFZFFZFZFF)V";
constexpr const char* kTunerCtor = "(ZFIFF)V";
constexpr const char* kStatusCtor = "(ZZIIIIIIZZZZIIIIIDILjava/lang/String;IIIZIZZDDIIZIIZIII)V";
constexpr const char* kTelemetryCtor = "(JIIIJJJJJJJJJIIIIIIDZZZZZIZJJJJJJ)V";

struct ClassCtor {
  jclass cls = nullptr;
  jmethodID ctor = nullptr;
};

struct JniCache {
  std::mutex mutex;
  ClassCtor namInfo, namResult, meters, tuner, status, telemetry;
};

JniCache& cache() {
  static JniCache c;
  return c;
}

bool resolve(JNIEnv* env, ClassCtor& cc, const char* clsName, const char* sig) {
  if (cc.cls != nullptr && cc.ctor != nullptr) return true;
  jclass local = env->FindClass(clsName);
  if (local == nullptr) {
    env->ExceptionClear();
    AMP_JNI_LOGW("JNI class not found: %s", clsName);
    return false;
  }
  jmethodID ctor = env->GetMethodID(local, "<init>", sig);
  if (ctor == nullptr) {
    env->ExceptionClear();
    env->DeleteLocalRef(local);
    AMP_JNI_LOGW("JNI ctor not found: %s%s", clsName, sig);
    return false;
  }
  cc.cls = static_cast<jclass>(env->NewGlobalRef(local));
  cc.ctor = ctor;
  env->DeleteLocalRef(local);
  return cc.cls != nullptr;
}

/// Returns a resolved class/ctor or nullptr (lazy + thread-safe).
const ClassCtor* classCtor(JNIEnv* env, ClassCtor JniCache::*member,
                           const char* clsName, const char* sig) {
  JniCache& c = cache();
  std::lock_guard<std::mutex> lock(c.mutex);
  ClassCtor& cc = c.*member;
  return resolve(env, cc, clsName, sig) ? &cc : nullptr;
}

jobject makeNamResult(JNIEnv* env, bool ok, const NamMetadata& meta,
                      const std::string& err) {
  const ClassCtor* res = classCtor(env, &JniCache::namResult, kNamResultClass, kNamResultCtor);
  if (res == nullptr) return nullptr;
  jobject info = nullptr;
  if (ok) {
    const ClassCtor* ic = classCtor(env, &JniCache::namInfo, kNamInfoClass, kNamInfoCtor);
    if (ic == nullptr) return nullptr;
    jstring arch = toJString(env, meta.architecture);
    jstring ver = toJString(env, meta.version);
    const jsize nCh = static_cast<jsize>(meta.allowedChannels.size());
    jintArray channels = env->NewIntArray(nCh);
    if (channels != nullptr && nCh > 0) {
      std::vector<jint> tmp(meta.allowedChannels.begin(), meta.allowedChannels.end());
      env->SetIntArrayRegion(channels, 0, nCh, tmp.data());
    }
    info = env->NewObject(ic->cls, ic->ctor, arch, ver,
                          static_cast<jdouble>(meta.sampleRate),
                          static_cast<jboolean>(meta.hasInputLevelDbu),
                          static_cast<jdouble>(meta.inputLevelDbu),
                          static_cast<jboolean>(meta.isSlimmable), channels,
                          static_cast<jint>(meta.weightCount));
    env->DeleteLocalRef(arch);
    env->DeleteLocalRef(ver);
    if (channels) env->DeleteLocalRef(channels);
    if (info == nullptr) return nullptr;
  }
  jstring jerr = ok ? nullptr : toJString(env, err.empty() ? "Unknown NAM load error" : err);
  jobject out = env->NewObject(res->cls, res->ctor, info, jerr);
  if (info) env->DeleteLocalRef(info);
  if (jerr) env->DeleteLocalRef(jerr);
  return out;
}

jobject makeStatus(JNIEnv* env, const AndroidAudioStatus& s) {
  const ClassCtor* cc = classCtor(env, &JniCache::status, kStatusClass, kStatusCtor);
  if (cc == nullptr) return nullptr;
  jstring msg = toJString(env, s.errorMessage);
  jobject o = env->NewObject(
      cc->cls, cc->ctor, static_cast<jboolean>(s.running),
      static_cast<jboolean>(s.liveInput), static_cast<jint>(s.sampleRate),
      static_cast<jint>(s.inputChannels), static_cast<jint>(s.inputBurstFrames),
      static_cast<jint>(s.outputBurstFrames), static_cast<jint>(s.inputBufferFrames),
      static_cast<jint>(s.outputBufferFrames),
      static_cast<jboolean>(s.inputSharingExclusive),
      static_cast<jboolean>(s.outputSharingExclusive),
      static_cast<jboolean>(s.inputLowLatency), static_cast<jboolean>(s.outputLowLatency),
      static_cast<jint>(s.inputPresetActual), static_cast<jint>(s.inputXRuns),
      static_cast<jint>(s.outputXRuns), static_cast<jint>(s.ringUnderruns),
      static_cast<jint>(s.ringOverruns), static_cast<jdouble>(s.estimatedRoundTripLatencyMs),
      static_cast<jint>(s.errorCode), msg,
      static_cast<jint>(s.inputDeviceIdActual), static_cast<jint>(s.inputFormatActual),
      static_cast<jint>(s.inputHardwareFormat), static_cast<jboolean>(s.adpfActive),
      static_cast<jint>(s.inputSessionId), static_cast<jboolean>(s.inputMMapUsed),
      static_cast<jboolean>(s.outputMMapUsed),
      static_cast<jdouble>(s.measuredInputLatencyMs),
      static_cast<jdouble>(s.measuredOutputLatencyMs),
      static_cast<jint>(s.outputFormatActual),
      static_cast<jint>(s.outputHardwareFormat),
      static_cast<jboolean>(s.mmapQuerySupported),
      static_cast<jint>(s.inputExclusiveResult),
      static_cast<jint>(s.outputExclusiveResult),
      static_cast<jboolean>(s.directUsbActive),
      static_cast<jint>(s.directUsbUacVersion),
      static_cast<jint>(s.directUsbPacketsPerUrb),
      static_cast<jint>(s.directUsbIsoErrors));
  env->DeleteLocalRef(msg);
  return o;
}

jobject makeMeters(JNIEnv* env, const AmpMetersSnapshot& m) {
  const ClassCtor* cc = classCtor(env, &JniCache::meters, kMetersClass, kMetersCtor);
  if (cc == nullptr) return nullptr;
  return env->NewObject(cc->cls, cc->ctor, static_cast<jfloat>(m.inputPeakLinear),
                        static_cast<jfloat>(m.inputRmsLinear),
                        static_cast<jboolean>(m.inputClipped),
                        static_cast<jfloat>(m.outputPeakLinear),
                        static_cast<jfloat>(m.outputRmsLinear),
                        static_cast<jboolean>(m.limiterActive),
                        static_cast<jfloat>(m.recordedDISeconds),
                        static_cast<jboolean>(m.isRecordingDI),
                        static_cast<jfloat>(m.rawInputPeakLinear),
                        static_cast<jfloat>(m.rawInputRmsLinear));
}

jobject makeTuner(JNIEnv* env, const TunerReading& t) {
  const ClassCtor* cc = classCtor(env, &JniCache::tuner, kTunerClass, kTunerCtor);
  if (cc == nullptr) return nullptr;
  return env->NewObject(cc->cls, cc->ctor, static_cast<jboolean>(t.valid),
                        static_cast<jfloat>(t.frequencyHz), static_cast<jint>(t.midiNote),
                        static_cast<jfloat>(t.centsOffset), static_cast<jfloat>(t.confidence));
}

jobject makeTelemetry(JNIEnv* env, const AmpRenderTelemetrySnapshot& t) {
  const ClassCtor* cc = classCtor(env, &JniCache::telemetry, kTelemetryClass, kTelemetryCtor);
  if (cc == nullptr) return nullptr;
  auto L = [](uint64_t v) { return static_cast<jlong>(v); };
  auto I = [](int64_t v) { return static_cast<jint>(v); };
  return env->NewObject(
      cc->cls, cc->ctor, L(t.callbackCount), I(t.minFrames), I(t.maxFrames),
      I(t.lastFrames), L(t.renderTotalNs), L(t.renderMaxNs), L(t.pullTotalNs),
      L(t.pullMaxNs), L(t.processMaxNs), L(t.pedalNamMaxNs), L(t.ampNamMaxNs),
      L(t.cabIrMaxNs), L(t.maxCallbackGapNs), I(t.overrunCount), I(t.nearOverrunCount),
      I(t.lateGapCount), I(t.pullErrorCount), I(t.lastPullStatus), I(t.xfadeCallbacks),
      static_cast<jdouble>(t.sampleRate), static_cast<jboolean>(t.ampLoaded),
      static_cast<jboolean>(t.pedalLoaded), static_cast<jboolean>(t.cabLoaded),
      static_cast<jboolean>(t.ampResampling), static_cast<jboolean>(t.pedalResampling),
      I(t.irTailPartitions), static_cast<jboolean>(t.dspOptimized), L(t.lifetimeCallbacks),
      L(t.lifetimeOverruns), L(t.lifetimeLateGaps), L(t.lifetimePullErrors),
      L(t.lifetimeMaxRenderNs), L(t.lifetimeMaxGapNs));
}

inline float finiteOr(float v, float fallback) { return std::isfinite(v) ? v : fallback; }

}  // namespace

#define AMP_JNI(ret, name) \
  extern "C" JNIEXPORT ret JNICALL Java_com_miniplayer_app_core_tone_NativeAmpBridge_##name

// MARK: - JNI_OnLoad (warm the class cache; lazy fallback on failure)

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* /*reserved*/) {
  JNIEnv* env = nullptr;
  if (vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK || env == nullptr) {
    return JNI_ERR;
  }
  (void)classCtor(env, &JniCache::namInfo, kNamInfoClass, kNamInfoCtor);
  (void)classCtor(env, &JniCache::namResult, kNamResultClass, kNamResultCtor);
  (void)classCtor(env, &JniCache::meters, kMetersClass, kMetersCtor);
  (void)classCtor(env, &JniCache::tuner, kTunerClass, kTunerCtor);
  (void)classCtor(env, &JniCache::status, kStatusClass, kStatusCtor);
  (void)classCtor(env, &JniCache::telemetry, kTelemetryClass, kTelemetryCtor);
  return JNI_VERSION_1_6;
}

// MARK: - Companion (@JvmStatic) helpers

AMP_JNI(jstring, nativeRunStandaloneNamJsonBytes)(JNIEnv* env, jclass /*cls*/,
                                                  jbyteArray utf8Bytes, jfloatArray input,
                                                  jfloatArray output) {
  if (utf8Bytes == nullptr || input == nullptr || output == nullptr) {
    return toJString(env, "Null argument");
  }
  const std::vector<uint8_t> bytes = byteArray(env, utf8Bytes);
  std::string err;
  auto model = NamModel::loadFromJsonBytes(bytes.data(), bytes.size(), 512, &err);
  if (!model) return toJString(env, err.empty() ? "Failed to load NAM model" : err);
  std::vector<float> in = floatArray(env, input);
  const jsize outLen = env->GetArrayLength(output);
  const int frames = static_cast<int>(std::min<jsize>(static_cast<jsize>(in.size()), outLen));
  std::vector<float> out(static_cast<size_t>(std::max(frames, 0)), 0.0f);
  int done = 0;
  while (done < frames) {
    const int n = std::min(frames - done, 512);
    model->process(in.data() + done, out.data() + done, n);
    done += n;
  }
  if (frames > 0) env->SetFloatArrayRegion(output, 0, frames, out.data());
  return nullptr;
}

AMP_JNI(jboolean, nativeRunStandaloneConvolver)(JNIEnv* env, jclass /*cls*/,
                                                jfloatArray impulse, jfloatArray input,
                                                jfloatArray output) {
  if (impulse == nullptr || input == nullptr || output == nullptr) return JNI_FALSE;
  const std::vector<float> ir = floatArray(env, impulse);
  const std::vector<float> in = floatArray(env, input);
  const jsize outLen = env->GetArrayLength(output);
  const int frames = static_cast<int>(std::min<jsize>(static_cast<jsize>(in.size()), outLen));
  if (ir.empty() || frames <= 0) return JNI_FALSE;
  IrCabinetConvolver conv;
  if (!conv.loadImpulse(ir)) return JNI_FALSE;
  std::vector<float> out(static_cast<size_t>(frames), 0.0f);
  conv.process(in.data(), out.data(), frames);
  env->SetFloatArrayRegion(output, 0, frames, out.data());
  return JNI_TRUE;
}

AMP_JNI(jstring, nativeProbeUsbAudioDescriptors)(JNIEnv* env, jclass /*cls*/,
                                                 jbyteArray rawDescriptors,
                                                 jint preferredSampleRate) {
  const std::vector<uint8_t> bytes = byteArray(env, rawDescriptors);
  const std::string summary = DirectUsbAudioEngine::probeDescriptors(
      bytes.data(), bytes.size(), static_cast<int32_t>(preferredSampleRate));
  return toJString(env, summary);
}

AMP_JNI(jint, nativeReconnectUsbKernelDriver)(JNIEnv* /*env*/, jclass /*cls*/,
                                              jint usbFd, jint interfaceNumber) {
  return static_cast<jint>(DirectUsbAudioEngine::reconnectKernelDriver(
      static_cast<int32_t>(usbFd), static_cast<int32_t>(interfaceNumber)));
}

// MARK: - Lifecycle & AAudio stream control

AMP_JNI(jlong, nativeCreate)(JNIEnv* /*env*/, jobject /*thiz*/, jdouble sampleRate,
                             jint maxBlockSize) {
  const double sr = (std::isfinite(sampleRate) && sampleRate > 1000.0) ? sampleRate : 48000.0;
  const int mb = std::clamp(static_cast<int>(maxBlockSize), 64, 8192);
  auto* h = new AmpHandle(sr, mb);
  {
    std::lock_guard<std::mutex> lock(registryMutex());
    registry().insert(h);
  }
  return static_cast<jlong>(reinterpret_cast<intptr_t>(h));
}

AMP_JNI(void, nativeDestroy)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  auto* h = reinterpret_cast<AmpHandle*>(static_cast<intptr_t>(handle));
  if (h == nullptr) return;
  {
    std::lock_guard<std::mutex> lock(registryMutex());
    if (registry().erase(h) == 0) return;  // unknown or already destroyed
  }
  // New calls now resolve to nullptr; wait for in-flight loaders/readers.
  while (h->activeCalls.load(std::memory_order_acquire) > 0) {
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  h->usbEngine.stop();
  h->engine.stop();
  delete h;
}

AMP_JNI(void, nativePrepare)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle,
                             jdouble sampleRate, jint maxBlockSize) {
  HandleRef h(handle);
  if (!h) return;
  if (h->engine.isRunning() || h->usbEngine.isRunning()) return;
  const double sr = (std::isfinite(sampleRate) && sampleRate > 1000.0) ? sampleRate : 48000.0;
  h->engine.prepareChain(sr, std::clamp(static_cast<int>(maxBlockSize), 64, 8192));
}

AMP_JNI(void, nativeReset)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (!h) return;
  if (h->usingDirectUsb.load(std::memory_order_acquire)) {
    h->usbEngine.resetChain();
  } else {
    h->engine.resetChain();
  }
}

AMP_JNI(jobject, nativeStartAudioStream)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                         jboolean liveInput, jint inputDeviceId,
                                         jint outputDeviceId, jint bufferFrames,
                                         jint requestedInputChannels,
                                         jint requestedInputPreset, jint inputFlags) {
  HandleRef h(handle);
  if (!h) {
    AndroidAudioStatus s;
    s.errorCode = -1;
    s.errorMessage = "Native amp engine is closed";
    return makeStatus(env, s);
  }
  h->usbEngine.stop();
  h->usingDirectUsb.store(false, std::memory_order_release);
  const AndroidAudioStatus s =
      h->engine.start(liveInput == JNI_TRUE, inputDeviceId, outputDeviceId,
                      std::clamp(static_cast<int>(bufferFrames), 16, 4096),
                      std::clamp(static_cast<int>(requestedInputChannels), 1, 16),
                      static_cast<int32_t>(requestedInputPreset),
                      static_cast<int32_t>(inputFlags));
  return makeStatus(env, s);
}

AMP_JNI(jobject, nativeStartDirectUsbAudioStream)(JNIEnv* env, jobject /*thiz*/,
                                                  jlong handle, jint usbFd,
                                                  jbyteArray rawDescriptors,
                                                  jint bufferFrames,
                                                  jint preferredSampleRate) {
  HandleRef h(handle);
  if (!h) {
    AndroidAudioStatus s;
    s.errorCode = -1;
    s.errorMessage = "Native amp engine is closed";
    return makeStatus(env, s);
  }
  h->engine.stop();
  h->usbEngine.stop();
  const std::vector<uint8_t> bytes = byteArray(env, rawDescriptors);
  const AndroidAudioStatus s = h->usbEngine.start(
      static_cast<int32_t>(usbFd), bytes.data(), bytes.size(),
      std::clamp(static_cast<int>(bufferFrames), 16, 4096),
      static_cast<int32_t>(preferredSampleRate));
  h->usingDirectUsb.store(s.running, std::memory_order_release);
  return makeStatus(env, s);
}

AMP_JNI(jstring, nativeGetDirectUsbDiagnostics)(JNIEnv* env, jobject /*thiz*/,
                                                jlong handle) {
  HandleRef h(handle);
  if (!h) return toJString(env, "");
  return toJString(env, h->usbEngine.lastDiagnosticSummary());
}

AMP_JNI(void, nativeStopAudioStream)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (!h) return;
  h->usbEngine.stop();
  h->engine.stop();
  h->usingDirectUsb.store(false, std::memory_order_release);
}

AMP_JNI(jboolean, nativeIsAudioStreamRunning)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (!h) return JNI_FALSE;
  const bool running = h->usingDirectUsb.load(std::memory_order_acquire)
                           ? h->usbEngine.isRunning()
                           : h->engine.isRunning();
  return running ? JNI_TRUE : JNI_FALSE;
}

AMP_JNI(jboolean, nativeIsAudioStreamDisconnected)(JNIEnv* /*env*/, jobject /*thiz*/,
                                                   jlong handle) {
  HandleRef h(handle);
  if (!h) return JNI_FALSE;
  const bool disc = h->usingDirectUsb.load(std::memory_order_acquire)
                        ? h->usbEngine.isDisconnected()
                        : h->engine.isDisconnected();
  return disc ? JNI_TRUE : JNI_FALSE;
}

AMP_JNI(jobject, nativeGetAudioStatus)(JNIEnv* env, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (!h) {
    AndroidAudioStatus s;
    s.errorCode = -1;
    s.errorMessage = "Native amp engine is closed";
    return makeStatus(env, s);
  }
  const AndroidAudioStatus s = h->usingDirectUsb.load(std::memory_order_acquire)
                                   ? h->usbEngine.status()
                                   : h->engine.status();
  return makeStatus(env, s);
}

// MARK: - Wait-free parameter push

AMP_JNI(void, nativeUpdateParametersPacked)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                            jbooleanArray bools, jintArray ints,
                                            jfloatArray floats) {
  HandleRef h(handle);
  if (!h || bools == nullptr || ints == nullptr || floats == nullptr) return;
  if (env->GetArrayLength(bools) < kBoolCount || env->GetArrayLength(ints) < kIntCount ||
      env->GetArrayLength(floats) < kFloatCount) {
    AMP_JNI_LOGW("updateParametersPacked: packed array length mismatch");
    return;
  }
  jboolean b[kBoolCount];
  jint i[kIntCount];
  jfloat f[kFloatCount];
  env->GetBooleanArrayRegion(bools, 0, kBoolCount, b);
  env->GetIntArrayRegion(ints, 0, kIntCount, i);
  env->GetFloatArrayRegion(floats, 0, kFloatCount, f);

  AmpChainParams p;  // defaults double as NaN/Inf fallbacks
  p.monitorEnabled = b[B_MONITOR_ENABLED] == JNI_TRUE;
  p.tunerMute = b[B_TUNER_MUTE] == JNI_TRUE;
  p.calibrateToModel = b[B_CALIBRATE_TO_MODEL] == JNI_TRUE;
  p.recordDI = b[B_RECORD_DI] == JNI_TRUE;
  p.gateEnabled = b[B_GATE_ENABLED] == JNI_TRUE;
  p.driveEnabled = b[B_DRIVE_ENABLED] == JNI_TRUE;
  p.ampEnabled = b[B_AMP_ENABLED] == JNI_TRUE;
  p.cabEnabled = b[B_CAB_ENABLED] == JNI_TRUE;
  p.cabSteepLpf = b[B_CAB_STEEP_LPF] == JNI_TRUE;
  p.eqEnabled = b[B_EQ_ENABLED] == JNI_TRUE;
  p.compEnabled = b[B_COMP_ENABLED] == JNI_TRUE;
  p.spaceEnabled = b[B_SPACE_ENABLED] == JNI_TRUE;
  p.delayEnabled = b[B_DELAY_ENABLED] == JNI_TRUE;
  p.delayPingPong = b[B_DELAY_PING_PONG] == JNI_TRUE;
  p.reverbEnabled = b[B_REVERB_ENABLED] == JNI_TRUE;

  p.inputChannel = static_cast<InputChannelMode>(std::clamp<jint>(i[I_INPUT_CHANNEL], 0, 2));
  p.driveMode = static_cast<DriveMode>(std::clamp<jint>(i[I_DRIVE_MODE], 0, 4));
  p.auditionSource = static_cast<AuditionSource>(std::clamp<jint>(i[I_AUDITION_SOURCE], 0, 5));

  p.interfaceDbu = finiteOr(f[F_INTERFACE_DBU], p.interfaceDbu);
  p.inputGainDb = std::clamp(finiteOr(f[F_INPUT_GAIN_DB], p.inputGainDb), -36.0f, 24.0f);
  p.masterGainLinear = finiteOr(f[F_MASTER_GAIN_LINEAR], p.masterGainLinear);
  p.gateThresholdDb = finiteOr(f[F_GATE_THRESHOLD_DB], p.gateThresholdDb);
  p.gateReleaseMs = finiteOr(f[F_GATE_RELEASE_MS], p.gateReleaseMs);
  p.driveAmount = finiteOr(f[F_DRIVE_AMOUNT], p.driveAmount);
  p.driveTone = finiteOr(f[F_DRIVE_TONE], p.driveTone);
  p.driveLevelDb = finiteOr(f[F_DRIVE_LEVEL_DB], p.driveLevelDb);
  p.pedalNamInputDb = finiteOr(f[F_PEDAL_NAM_INPUT_DB], p.pedalNamInputDb);
  p.pedalNamMix = finiteOr(f[F_PEDAL_NAM_MIX], p.pedalNamMix);
  p.pedalNamTone = finiteOr(f[F_PEDAL_NAM_TONE], p.pedalNamTone);
  p.ampInputTrimDb = finiteOr(f[F_AMP_INPUT_TRIM_DB], p.ampInputTrimDb);
  p.ampOutputDb = finiteOr(f[F_AMP_OUTPUT_DB], p.ampOutputDb);
  p.ampSlimRatio = finiteOr(f[F_AMP_SLIM_RATIO], p.ampSlimRatio);
  p.cabHpfHz = finiteOr(f[F_CAB_HPF_HZ], p.cabHpfHz);
  p.cabLpfHz = finiteOr(f[F_CAB_LPF_HZ], p.cabLpfHz);
  p.cabLevelDb = finiteOr(f[F_CAB_LEVEL_DB], p.cabLevelDb);
  p.eqBassDb = finiteOr(f[F_EQ_BASS_DB], p.eqBassDb);
  p.eqMidDb = finiteOr(f[F_EQ_MID_DB], p.eqMidDb);
  p.eqTrebleDb = finiteOr(f[F_EQ_TREBLE_DB], p.eqTrebleDb);
  p.eqPresenceDb = finiteOr(f[F_EQ_PRESENCE_DB], p.eqPresenceDb);
  p.compThresholdDb = finiteOr(f[F_COMP_THRESHOLD_DB], p.compThresholdDb);
  p.compRatio = finiteOr(f[F_COMP_RATIO], p.compRatio);
  p.delayTimeMs = finiteOr(f[F_DELAY_TIME_MS], p.delayTimeMs);
  p.delayFeedback = finiteOr(f[F_DELAY_FEEDBACK], p.delayFeedback);
  p.delayToneHz = finiteOr(f[F_DELAY_TONE_HZ], p.delayToneHz);
  p.delayMix = finiteOr(f[F_DELAY_MIX], p.delayMix);
  p.reverbDecay = finiteOr(f[F_REVERB_DECAY], p.reverbDecay);
  p.reverbDamping = finiteOr(f[F_REVERB_DAMPING], p.reverbDamping);
  p.reverbMix = finiteOr(f[F_REVERB_MIX], p.reverbMix);
  p.sectionLevelOffsetDb = finiteOr(f[F_SECTION_LEVEL_OFFSET_DB], p.sectionLevelOffsetDb);
  p.sectionPan = finiteOr(f[F_SECTION_PAN], p.sectionPan);
  h->chain.updateParams(p);
}

// MARK: - Background asset loading

AMP_JNI(jobject, nativeLoadAmpNamFile)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                       jstring path, jfloat stageCompensationDb) {
  HandleRef h(handle);
  NamMetadata meta;
  std::string err;
  if (!h) return makeNamResult(env, false, meta, "Native amp engine is closed");
  const bool ok = h->chain.loadAmpNamFile(fromJString(env, path), &meta, &err,
                                          finiteOr(stageCompensationDb, 0.0f));
  return makeNamResult(env, ok, meta, err);
}

AMP_JNI(jobject, nativeLoadAmpNamJsonBytes)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                            jbyteArray utf8Bytes, jfloat stageCompensationDb) {
  HandleRef h(handle);
  NamMetadata meta;
  std::string err;
  if (!h) return makeNamResult(env, false, meta, "Native amp engine is closed");
  const std::vector<uint8_t> bytes = byteArray(env, utf8Bytes);
  const bool ok = h->chain.loadAmpNamJsonBytes(bytes.data(), bytes.size(), &meta, &err,
                                               finiteOr(stageCompensationDb, 0.0f));
  return makeNamResult(env, ok, meta, err);
}

AMP_JNI(void, nativeClearAmpNam)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (h) h->chain.clearAmpNam();
}

AMP_JNI(jobject, nativeLoadPedalNamFile)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                         jstring path, jfloat stageCompensationDb) {
  HandleRef h(handle);
  NamMetadata meta;
  std::string err;
  if (!h) return makeNamResult(env, false, meta, "Native amp engine is closed");
  const bool ok = h->chain.loadPedalNamFile(fromJString(env, path), &meta, &err,
                                            finiteOr(stageCompensationDb, 0.0f));
  return makeNamResult(env, ok, meta, err);
}

AMP_JNI(jobject, nativeLoadPedalNamJsonBytes)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                              jbyteArray utf8Bytes,
                                              jfloat stageCompensationDb) {
  HandleRef h(handle);
  NamMetadata meta;
  std::string err;
  if (!h) return makeNamResult(env, false, meta, "Native amp engine is closed");
  const std::vector<uint8_t> bytes = byteArray(env, utf8Bytes);
  const bool ok = h->chain.loadPedalNamJsonBytes(bytes.data(), bytes.size(), &meta, &err,
                                                 finiteOr(stageCompensationDb, 0.0f));
  return makeNamResult(env, ok, meta, err);
}

AMP_JNI(void, nativeClearPedalNam)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (h) h->chain.clearPedalNam();
}

AMP_JNI(jstring, nativeLoadCabIrFile)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                      jstring path) {
  HandleRef h(handle);
  if (!h) return toJString(env, "Native amp engine is closed");
  std::string err;
  if (h->chain.loadCabIrFile(fromJString(env, path), &err)) return nullptr;
  return toJString(env, err.empty() ? "Failed to load cabinet IR" : err);
}

AMP_JNI(jstring, nativeLoadCabIrWavBytes)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                          jbyteArray wavBytes) {
  HandleRef h(handle);
  if (!h) return toJString(env, "Native amp engine is closed");
  const std::vector<uint8_t> bytes = byteArray(env, wavBytes);
  std::string err;
  if (h->chain.loadCabIrWavBytes(bytes.data(), bytes.size(), &err)) return nullptr;
  return toJString(env, err.empty() ? "Failed to load cabinet IR" : err);
}

AMP_JNI(jstring, nativeLoadCabIrSamples)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                         jfloatArray samples) {
  HandleRef h(handle);
  if (!h) return toJString(env, "Native amp engine is closed");
  const std::vector<float> ir = floatArray(env, samples);
  if (ir.empty()) return toJString(env, "Empty impulse response");
  if (h->chain.loadCabIrSamples(ir)) return nullptr;
  return toJString(env, "Failed to load impulse response samples");
}

AMP_JNI(void, nativeClearCabIr)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (h) h->chain.clearCabIr();
}

AMP_JNI(jstring, nativeLoadAuditionSampleFile)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                               jint sourceOrdinal, jstring path) {
  HandleRef h(handle);
  if (!h) return toJString(env, "Native amp engine is closed");
  if (sourceOrdinal < 0 || sourceOrdinal > 5) return toJString(env, "Invalid audition source");
  std::string err;
  if (h->chain.loadAuditionSampleFile(static_cast<AuditionSource>(sourceOrdinal),
                                      fromJString(env, path), &err)) {
    return nullptr;
  }
  return toJString(env, err.empty() ? "Failed to load DI sample" : err);
}

AMP_JNI(jstring, nativeLoadAuditionSampleWavBytes)(JNIEnv* env, jobject /*thiz*/,
                                                   jlong handle, jint sourceOrdinal,
                                                   jbyteArray wavBytes) {
  HandleRef h(handle);
  if (!h) return toJString(env, "Native amp engine is closed");
  if (sourceOrdinal < 0 || sourceOrdinal > 5) return toJString(env, "Invalid audition source");
  const std::vector<uint8_t> bytes = byteArray(env, wavBytes);
  std::string err;
  if (h->chain.loadAuditionSampleWavBytes(static_cast<AuditionSource>(sourceOrdinal),
                                          bytes.data(), bytes.size(), &err)) {
    return nullptr;
  }
  return toJString(env, err.empty() ? "Failed to load DI sample" : err);
}

AMP_JNI(void, nativeClearSpaceTails)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (h) h->chain.clearSpaceTails();
}

AMP_JNI(void, nativeCollectGarbage)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (h) h->chain.collectGarbage();
}

AMP_JNI(void, nativeClearRecordedDI)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (h) h->chain.clearRecordedDI();
}

// MARK: - Telemetry, meters & tuner

AMP_JNI(jobject, nativeReadMeters)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                   jboolean resetClip) {
  HandleRef h(handle);
  if (!h) return makeMeters(env, AmpMetersSnapshot{});
  return makeMeters(env, h->chain.readMeters(resetClip == JNI_TRUE));
}

AMP_JNI(jobject, nativeComputeTunerReading)(JNIEnv* env, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (!h) return makeTuner(env, TunerReading{});
  return makeTuner(env, h->chain.computeTunerReading());
}

AMP_JNI(jobject, nativeDrainRenderTelemetry)(JNIEnv* env, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (!h) return makeTelemetry(env, AmpRenderTelemetrySnapshot{});
  return makeTelemetry(env, h->chain.drainRenderTelemetry());
}

AMP_JNI(jobject, nativePeekRenderTelemetry)(JNIEnv* env, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (!h) return makeTelemetry(env, AmpRenderTelemetrySnapshot{});
  return makeTelemetry(env, h->chain.peekRenderTelemetry());
}

AMP_JNI(void, nativeResetRenderTelemetry)(JNIEnv* /*env*/, jobject /*thiz*/, jlong handle) {
  HandleRef h(handle);
  if (h) h->chain.resetRenderTelemetry();
}

// MARK: - Offline deterministic render

AMP_JNI(void, nativeProcessOffline)(JNIEnv* env, jobject /*thiz*/, jlong handle,
                                    jfloatArray inL, jfloatArray inR, jfloatArray outL,
                                    jfloatArray outR, jint frameCount) {
  if (outL == nullptr || outR == nullptr || frameCount <= 0) return;
  jsize frames = std::min({static_cast<jsize>(frameCount), env->GetArrayLength(outL),
                           env->GetArrayLength(outR)});
  std::vector<float> l, r;
  if (inL != nullptr) {
    l = floatArray(env, inL);
    frames = std::min(frames, static_cast<jsize>(l.size()));
  }
  if (inR != nullptr) {
    r = floatArray(env, inR);
    frames = std::min(frames, static_cast<jsize>(r.size()));
  }
  if (frames <= 0) return;
  std::vector<float> oL(static_cast<size_t>(frames), 0.0f);
  std::vector<float> oR(static_cast<size_t>(frames), 0.0f);
  HandleRef h(handle);
  if (h && !h->usbEngine.isRunning()) {
    // Refused (outputs stay silent) while AAudio or Direct USB streams are live.
    (void)h->engine.processOffline(inL ? l.data() : nullptr, inR ? r.data() : nullptr,
                                   oL.data(), oR.data(), static_cast<int32_t>(frames));
  }
  env->SetFloatArrayRegion(outL, 0, frames, oL.data());
  env->SetFloatArrayRegion(outR, 0, frames, oR.data());
}

#include "AndroidAudioEngine.h"

#include <android/log.h>
#include <android/performance_hint.h>
#include <dlfcn.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstring>

#define AMP_LOG_TAG "MiniPlayerAmp"
#define AMP_LOGI(...) __android_log_print(ANDROID_LOG_INFO, AMP_LOG_TAG, __VA_ARGS__)
#define AMP_LOGW(...) __android_log_print(ANDROID_LOG_WARN, AMP_LOG_TAG, __VA_ARGS__)

namespace miniplayer::amp {
namespace {

inline uint64_t nowNs() {
  return static_cast<uint64_t>(
      std::chrono::duration_cast<std::chrono::nanoseconds>(
          std::chrono::steady_clock::now().time_since_epoch())
          .count());
}

std::string resultText(aaudio_result_t r) {
  const char* t = AAudio_convertResultToText(r);
  return t ? std::string(t) : std::to_string(static_cast<int>(r));
}

constexpr int32_t kNoPreset = -1;

InputSampleFormat toInputSampleFormat(aaudio_format_t fmt) {
  switch (fmt) {
    case AAUDIO_FORMAT_PCM_FLOAT:
      return InputSampleFormat::PcmFloat;
    case AAUDIO_FORMAT_PCM_I32:
      return InputSampleFormat::PcmI32;
    case AAUDIO_FORMAT_PCM_I24_PACKED:
      return InputSampleFormat::PcmI24Packed;
    case AAUDIO_FORMAT_PCM_I16:
      return InputSampleFormat::PcmI16;
    default:
      return InputSampleFormat::Unspecified;
  }
}

bool isPresetSupportedOnApi(int32_t preset) {
  if (preset == kNoPreset) return true;
  if (preset == AAUDIO_INPUT_PRESET_VOICE_PERFORMANCE) {
    if (__builtin_available(android 29, *)) return true;
    return false;
  }
  if (preset == AAUDIO_INPUT_PRESET_UNPROCESSED ||
      preset == AAUDIO_INPUT_PRESET_GENERIC ||
      preset == AAUDIO_INPUT_PRESET_VOICE_RECOGNITION ||
      preset == AAUDIO_INPUT_PRESET_CAMCORDER ||
      preset == AAUDIO_INPUT_PRESET_VOICE_COMMUNICATION) {
    if (__builtin_available(android 28, *)) return true;
    return false;
  }
  return false;
}

/// Resolves private-but-stable Oboe extension `AAudioStream_isMMapUsed` once
/// off the audio RT thread (returns nullptr gracefully if unavailable).
using IsMMapFn = bool (*)(AAudioStream*);

IsMMapFn resolveIsMMapFn() {
  static const IsMMapFn fn = []() -> IsMMapFn {
    void* sym = dlsym(RTLD_DEFAULT, "AAudioStream_isMMapUsed");
    if (sym == nullptr) {
      void* lib = dlopen("libaaudio.so", RTLD_NOLOAD | RTLD_LAZY);
      if (lib != nullptr) {
        sym = dlsym(lib, "AAudioStream_isMMapUsed");
      }
    }
    return reinterpret_cast<IsMMapFn>(sym);
  }();
  return fn;
}

bool isMMapQuerySupported() { return resolveIsMMapFn() != nullptr; }

bool queryStreamIsMMapUsed(AAudioStream* stream) {
  if (stream == nullptr) return false;
  const IsMMapFn fn = resolveIsMMapFn();
  return fn != nullptr ? fn(stream) : false;
}

/// Computes live hardware latency (ms) via `AAudioStream_getTimestamp` using
/// Oboe's `AudioStreamAAudio::calculateLatencyMillis()` formula. Returns 0.0
/// when the stream has not warmed up or reports an out-of-range timestamp.
double measureStreamLatencyMs(AAudioStream* stream, bool isOutput,
                              int32_t sampleRate) {
  if (stream == nullptr || sampleRate <= 1000) return 0.0;
  if (AAudioStream_getState(stream) != AAUDIO_STREAM_STATE_STARTED) return 0.0;
  int64_t hwPos = 0;
  int64_t hwTimeNs = 0;
  if (AAudioStream_getTimestamp(stream, CLOCK_MONOTONIC, &hwPos, &hwTimeNs) !=
          AAUDIO_OK ||
      hwTimeNs <= 0 || hwPos < 0) {
    return 0.0;
  }
  const int64_t appPos = isOutput ? AAudioStream_getFramesWritten(stream)
                                  : AAudioStream_getFramesRead(stream);
  if (appPos <= 0) return 0.0;
  struct timespec ts {};
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0.0;
  const double nowNsD = static_cast<double>(ts.tv_sec) * 1e9 +
                        static_cast<double>(ts.tv_nsec);
  const double frameDeltaNs =
      (static_cast<double>(appPos - hwPos) * 1e9) /
      static_cast<double>(sampleRate);
  const double appHwTimeNs = static_cast<double>(hwTimeNs) + frameDeltaNs;
  const double latencyMs =
      (isOutput ? (appHwTimeNs - nowNsD) : (nowNsD - appHwTimeNs)) / 1e6;
  return (std::isfinite(latencyMs) && latencyMs >= 0.0 && latencyMs <= 500.0)
             ? latencyMs
             : 0.0;
}

}  // namespace

AndroidAudioEngine::AndroidAudioEngine(AmpSignalChain* chain) : chain_(chain) {}

AndroidAudioEngine::~AndroidAudioEngine() { stop(); }

// MARK: - Stream setup

aaudio_result_t AndroidAudioEngine::openOutput(int32_t deviceId,
                                               int32_t bufferFrames,
                                               bool allowExclusive) {
  aaudio_result_t lastErr = AAUDIO_ERROR_UNAVAILABLE;
  outputExclusiveResult_ = allowExclusive ? AAUDIO_ERROR_UNAVAILABLE : 1;

  auto tryOpenOut = [&](aaudio_sharing_mode_t sharing, aaudio_format_t reqFmt,
                        bool requireExclusive, bool requireMMap) -> bool {
    AAudioStreamBuilder* b = nullptr;
    aaudio_result_t r = AAudio_createStreamBuilder(&b);
    if (r != AAUDIO_OK || b == nullptr) {
      lastErr = (r != AAUDIO_OK) ? r : AAUDIO_ERROR_INTERNAL;
      if (requireExclusive && outputExclusiveResult_ != -1) {
        outputExclusiveResult_ = static_cast<int32_t>(lastErr);
      }
      return false;
    }
    AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_OUTPUT);
    AAudioStreamBuilder_setDeviceId(b, deviceId > 0 ? deviceId : AAUDIO_UNSPECIFIED);
    AAudioStreamBuilder_setFormat(b, reqFmt);
    AAudioStreamBuilder_setChannelCount(b, 2);
    // Never force 48 kHz: let AudioFlinger/MMAP pick the hardware mixer rate
    // so the stream stays low-latency & MMAP eligible, and keep
    // AAUDIO_SESSION_ID_NONE so MMAP EXCLUSIVE/SHARED is allowed.
    AAudioStreamBuilder_setSampleRate(b, AAUDIO_UNSPECIFIED);
    AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    AAudioStreamBuilder_setSharingMode(b, sharing);
    if (__builtin_available(android 28, *)) {
      // USAGE_GAME + SPATIALIZATION_BEHAVIOR_NEVER bypasses OEM media/Dolby/
      // Holo Audio post-processing pipelines on ColorOS/OxygenOS/Android 13-17
      // that otherwise add 15-25 ms and disqualify MMAP.
      AAudioStreamBuilder_setUsage(b, AAUDIO_USAGE_GAME);
    }
    if (__builtin_available(android 29, *)) {
      AAudioStreamBuilder_setAllowedCapturePolicy(b, AAUDIO_ALLOW_CAPTURE_BY_ALL);
    }
    if (__builtin_available(android 32, *)) {
      AAudioStreamBuilder_setSpatializationBehavior(
          b, AAUDIO_SPATIALIZATION_BEHAVIOR_NEVER);
    }
    AAudioStreamBuilder_setDataCallback(b, &AndroidAudioEngine::outputCallback, this);
    AAudioStreamBuilder_setErrorCallback(b, &AndroidAudioEngine::errorCallback, this);
    AAudioStream* s = nullptr;
    r = AAudioStreamBuilder_openStream(b, &s);
    AAudioStreamBuilder_delete(b);
    if (r != AAUDIO_OK || s == nullptr) {
      lastErr = (r != AAUDIO_OK) ? r : AAUDIO_ERROR_INTERNAL;
      if (requireExclusive && outputExclusiveResult_ != -1) {
        outputExclusiveResult_ = static_cast<int32_t>(lastErr);
      }
      return false;
    }

    const aaudio_format_t actualFmt = AAudioStream_getFormat(s);
    const InputSampleFormat parsedFmt = toInputSampleFormat(actualFmt);
    const aaudio_sharing_mode_t actualSharing = AAudioStream_getSharingMode(s);
    const bool mmapUsed = queryStreamIsMMapUsed(s);

    if (!isSupportedInputFormat(parsedFmt)) {
      AAudioStream_close(s);
      lastErr = AAUDIO_ERROR_INVALID_FORMAT;
      if (requireExclusive && outputExclusiveResult_ != -1) {
        outputExclusiveResult_ = static_cast<int32_t>(lastErr);
      }
      return false;
    }
    if (requireExclusive && actualSharing != AAUDIO_SHARING_MODE_EXCLUSIVE) {
      AAudioStream_close(s);
      lastErr = AAUDIO_ERROR_UNAVAILABLE;
      outputExclusiveResult_ = -1;  // Downgraded to SHARED by HAL/AudioServer
      return false;
    }
    if (requireMMap && !mmapUsed) {
      AAudioStream_close(s);
      lastErr = AAUDIO_ERROR_UNAVAILABLE;
      return false;
    }

    outStream_ = s;
    outputFormat_ = parsedFmt;
    outputFormatActual_ = static_cast<int32_t>(actualFmt);
    outputHardwareFormat_ = 0;
    if (__builtin_available(android 34, *)) {
      const aaudio_format_t hwFmt = AAudioStream_getHardwareFormat(s);
      outputHardwareFormat_ = hwFmt > 0 ? static_cast<int32_t>(hwFmt) : 0;
    }
    outputMMapUsed_ = mmapUsed;
    if (actualSharing == AAUDIO_SHARING_MODE_EXCLUSIVE) {
      outputExclusiveResult_ = 0;
    }

    const int32_t burst = std::max<int32_t>(1, AAudioStream_getFramesPerBurst(s));
    const int32_t cap = std::max<int32_t>(burst, AAudioStream_getBufferCapacityInFrames(s));
    const int32_t desired =
        (bufferFrames <= 64 &&
         (burst >= 128 || mmapUsed || actualSharing == AAUDIO_SHARING_MODE_EXCLUSIVE))
            ? burst
            : std::max(burst * 2, bufferFrames);
    const int32_t target = std::clamp(desired, burst, cap);
    AAudioStream_setBufferSizeInFrames(s, target);
    outBurst_ = burst;
    const int32_t actualBuf = AAudioStream_getBufferSizeInFrames(s);
    outBufferFramesTarget_ = actualBuf > 0 ? actualBuf : target;
    outMaxTuneFrames_ = std::clamp(std::max(burst * 3, outBufferFramesTarget_),
                                   outBufferFramesTarget_, cap);
    outLatencyTunerEnabled_ = (outBufferFramesTarget_ < outMaxTuneFrames_);
    outTunerIdleCountdown_ = 10;
    lastOutXRuns_ = std::max<int32_t>(0, AAudioStream_getXRunCount(s));
    AMP_LOGI(
        "AAudio output opened dev=%d(req=%d) ch=%d sr=%d sharing=%s mmap=%d(api=%d) perf=%d fmt=%d hwFmt=%d burst=%d buf=%d cap=%d",
        AAudioStream_getDeviceId(s), deviceId, AAudioStream_getChannelCount(s),
        AAudioStream_getSampleRate(s),
        actualSharing == AAUDIO_SHARING_MODE_EXCLUSIVE ? "EXCL" : "SHARED",
        outputMMapUsed_ ? 1 : 0, isMMapQuerySupported() ? 1 : 0,
        static_cast<int>(AAudioStream_getPerformanceMode(s)),
        outputFormatActual_, outputHardwareFormat_, burst,
        outBufferFramesTarget_, cap);
    return true;
  };

  // Tier 1: Hardware-native MMAP EXCLUSIVE (when no backing track is active).
  // Try UNSPECIFIED first so USB DACs exposing I24/I32/I16 match natively.
  if (allowExclusive) {
    if (tryOpenOut(AAUDIO_SHARING_MODE_EXCLUSIVE, AAUDIO_FORMAT_UNSPECIFIED,
                   /*requireExclusive=*/true, /*requireMMap=*/false)) {
      return AAUDIO_OK;
    }
    if (__builtin_available(android 31, *)) {
      if (tryOpenOut(AAUDIO_SHARING_MODE_EXCLUSIVE, AAUDIO_FORMAT_PCM_I24_PACKED,
                     /*requireExclusive=*/true, /*requireMMap=*/false) ||
          tryOpenOut(AAUDIO_SHARING_MODE_EXCLUSIVE, AAUDIO_FORMAT_PCM_I32,
                     /*requireExclusive=*/true, /*requireMMap=*/false)) {
        return AAUDIO_OK;
      }
    }
    if (tryOpenOut(AAUDIO_SHARING_MODE_EXCLUSIVE, AAUDIO_FORMAT_PCM_I16,
                   /*requireExclusive=*/true, /*requireMMap=*/false)) {
      return AAUDIO_OK;
    }
  }

  // Tier 2: Hardware-native MMAP SHARED (coexists with Practice backing track).
  if (isMMapQuerySupported() &&
      tryOpenOut(AAUDIO_SHARING_MODE_SHARED, AAUDIO_FORMAT_UNSPECIFIED,
                 /*requireExclusive=*/false, /*requireMMap=*/true)) {
    return AAUDIO_OK;
  }

  // Tier 3: SHARED FastMixer fallback (prefer FLOAT, then UNSPECIFIED).
  if (tryOpenOut(AAUDIO_SHARING_MODE_SHARED, AAUDIO_FORMAT_PCM_FLOAT,
                 /*requireExclusive=*/false, /*requireMMap=*/false) ||
      tryOpenOut(AAUDIO_SHARING_MODE_SHARED, AAUDIO_FORMAT_UNSPECIFIED,
                 /*requireExclusive=*/false, /*requireMMap=*/false)) {
    return AAUDIO_OK;
  }

  outStream_ = nullptr;
  return lastErr;
}

aaudio_result_t AndroidAudioEngine::openInput(int32_t deviceId,
                                              int32_t sampleRate,
                                              int32_t outCapacityFrames,
                                              int32_t requestedChannels,
                                              int32_t requestedPreset,
                                              int32_t inputFlags) {
  const int32_t req = std::clamp(requestedChannels, 1, kMaxInputChannels);
  std::array<int32_t, 2> channelLadder{req, 1};
  const int channelSteps = (req == 1) ? 1 : 2;
  const bool preferHighRes = (inputFlags & kInputFlagPreferHighRes) != 0;
  const bool unprocessedUnsupported =
      (inputFlags & kInputFlagUnprocessedUnsupported) != 0;
  const bool isUsbDevice = (inputFlags & kInputFlagUsbDevice) != 0;

  std::array<int32_t, 7> presets{};
  int presetCount = 0;
  auto pushPresetUnique = [&](int32_t p) {
    if (!isPresetSupportedOnApi(p)) return;
    for (int i = 0; i < presetCount; ++i) {
      if (presets[i] == p) return;
    }
    if (presetCount < static_cast<int>(presets.size())) {
      presets[presetCount++] = p;
    }
  };

  const bool hasExplicitPreset =
      requestedPreset > 0 && isPresetSupportedOnApi(requestedPreset);
  if (hasExplicitPreset) {
    pushPresetUnique(requestedPreset);
  }
  if (isUsbDevice) {
    // On many Qualcomm/Oplus/Xiaomi Android ROMs, `UNPROCESSED` on USB Audio
    // routes through the built-in MEMS mic calibration gain table (+20-30 dB
    // digital boost + -0.5 dBFS soft-limiter) even though
    // `PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED` reports true for the internal
    // mic. `GENERIC` (`MIC`) delivers unity-gain, unclipped USB capture on
    // both AOSP and OEM ROMs, so prefer it first in Auto mode for USB devices.
    pushPresetUnique(AAUDIO_INPUT_PRESET_GENERIC);
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_PERFORMANCE);
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_RECOGNITION);
    pushPresetUnique(AAUDIO_INPUT_PRESET_CAMCORDER);
    pushPresetUnique(AAUDIO_INPUT_PRESET_UNPROCESSED);
  } else if (unprocessedUnsupported) {
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_PERFORMANCE);
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_RECOGNITION);
    pushPresetUnique(AAUDIO_INPUT_PRESET_GENERIC);
    pushPresetUnique(AAUDIO_INPUT_PRESET_UNPROCESSED);
    pushPresetUnique(AAUDIO_INPUT_PRESET_CAMCORDER);
  } else {
    pushPresetUnique(AAUDIO_INPUT_PRESET_UNPROCESSED);
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_PERFORMANCE);
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_RECOGNITION);
    pushPresetUnique(AAUDIO_INPUT_PRESET_GENERIC);
    pushPresetUnique(AAUDIO_INPUT_PRESET_CAMCORDER);
  }
  pushPresetUnique(kNoPreset);

  const int32_t sharedInputCap =
      std::max<int32_t>(4096, std::max<int32_t>(outCapacityFrames, 256) * 2);
  aaudio_result_t lastErr = AAUDIO_ERROR_UNAVAILABLE;
  inputExclusiveResult_ = AAUDIO_ERROR_UNAVAILABLE;

  // Some Android USB MMAP capture profiles only advertise stereo (2ch) or
  // unspecified channel counts even for 1-ch USB interfaces; try these in
  // MMAP phases before falling back to legacy FastCapture.
  std::array<int32_t, 3> mmapChannelLadder{};
  int mmapChannelSteps = 0;
  auto pushMMapCh = [&](int32_t chVal) {
    for (int i = 0; i < mmapChannelSteps; ++i) {
      if (mmapChannelLadder[i] == chVal) return;
    }
    if (mmapChannelSteps < static_cast<int>(mmapChannelLadder.size())) {
      mmapChannelLadder[mmapChannelSteps++] = chVal;
    }
  };
  pushMMapCh(req);
  pushMMapCh(AAUDIO_UNSPECIFIED);
  pushMMapCh(2);

  auto tryOpen = [&](int32_t devId, int32_t chReq, int32_t preset,
                     aaudio_sharing_mode_t sharing, aaudio_format_t reqFmt,
                     bool requireExclusive, bool requireMMap,
                     bool requireExactDevice,
                     bool requireLowLatency = false) -> bool {
    AAudioStreamBuilder* b = nullptr;
    aaudio_result_t r = AAudio_createStreamBuilder(&b);
    if (r != AAUDIO_OK || b == nullptr) {
      lastErr = (r != AAUDIO_OK) ? r : AAUDIO_ERROR_INTERNAL;
      if (requireExclusive && inputExclusiveResult_ != -1) {
        inputExclusiveResult_ = static_cast<int32_t>(lastErr);
      }
      return false;
    }
    AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_INPUT);
    AAudioStreamBuilder_setDeviceId(b, devId > 0 ? devId : AAUDIO_UNSPECIFIED);
    AAudioStreamBuilder_setFormat(b, reqFmt);
    if (chReq > 0) {
      AAudioStreamBuilder_setChannelCount(b, chReq);
    } else {
      AAudioStreamBuilder_setChannelCount(b, AAUDIO_UNSPECIFIED);
    }
    AAudioStreamBuilder_setSampleRate(b, sampleRate);
    AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    AAudioStreamBuilder_setSharingMode(b, sharing);
    if (__builtin_available(android 30, *)) {
      AAudioStreamBuilder_setPrivacySensitive(b, false);
    }
    // For SHARED (and legacy FastCapture) streams, guarantee >= 4096f capacity
    // per Oboe FullDuplexStream guidance (does not add latency since we drain
    // and cap backlog in FullDuplexPullPolicy). Leave UNSPECIFIED on EXCLUSIVE
    // MMAP attempts so hardware MMAP ring sizes are never rejected.
    if (!requireExclusive && !requireMMap) {
      AAudioStreamBuilder_setBufferCapacityInFrames(b, sharedInputCap);
    }
    if (preset != kNoPreset) {
      if (__builtin_available(android 28, *)) {
        AAudioStreamBuilder_setInputPreset(b, preset);
      }
    }
    // Never request AAUDIO_SESSION_ID_ALLOCATE: AOSP IAAudioService::openStream
    // explicitly forbids non-NONE session IDs on low-latency MMAP paths (both
    // EXCLUSIVE and SHARED), silently downgrading to legacy AudioRecord.
    // Input is pulled synchronously via non-blocking AAudioStream_read(..., 0)
    // inside outputCallback (no input data callback thread!).
    AAudioStreamBuilder_setErrorCallback(b, &AndroidAudioEngine::errorCallback, this);
    AAudioStream* s = nullptr;
    r = AAudioStreamBuilder_openStream(b, &s);
    AAudioStreamBuilder_delete(b);
    if (r != AAUDIO_OK || s == nullptr) {
      lastErr = (r != AAUDIO_OK) ? r : AAUDIO_ERROR_INTERNAL;
      if (requireExclusive && inputExclusiveResult_ != -1) {
        inputExclusiveResult_ = static_cast<int32_t>(lastErr);
      }
      return false;
    }

    const bool rateOk = AAudioStream_getSampleRate(s) == sampleRate;
    const aaudio_format_t actualFmt = AAudioStream_getFormat(s);
    const InputSampleFormat parsedFmt = toInputSampleFormat(actualFmt);
    const int32_t ch = AAudioStream_getChannelCount(s);
    const aaudio_sharing_mode_t actualSharing = AAudioStream_getSharingMode(s);
    const aaudio_performance_mode_t actualPerf = AAudioStream_getPerformanceMode(s);
    const int32_t actualDevId = AAudioStream_getDeviceId(s);
    const bool mmapUsed = queryStreamIsMMapUsed(s);

    if (!rateOk || !isSupportedInputFormat(parsedFmt) || ch < 1 ||
        ch > kMaxInputChannels) {
      AAudioStream_close(s);
      lastErr = rateOk ? AAUDIO_ERROR_INVALID_FORMAT : AAUDIO_ERROR_INVALID_RATE;
      return false;
    }
    if (requireExclusive && actualSharing != AAUDIO_SHARING_MODE_EXCLUSIVE) {
      AAudioStream_close(s);
      lastErr = AAUDIO_ERROR_UNAVAILABLE;
      inputExclusiveResult_ = -1;  // Downgraded to SHARED by HAL/AudioServer
      return false;
    }
    if (requireMMap && !mmapUsed) {
      AAudioStream_close(s);
      lastErr = AAUDIO_ERROR_UNAVAILABLE;
      return false;
    }
    if (requireLowLatency && actualPerf != AAUDIO_PERFORMANCE_MODE_LOW_LATENCY) {
      AAudioStream_close(s);
      lastErr = AAUDIO_ERROR_UNAVAILABLE;
      return false;
    }
    if (requireLowLatency &&
        (reqFmt == AAUDIO_FORMAT_PCM_I24_PACKED || reqFmt == AAUDIO_FORMAT_PCM_I32)) {
      if (__builtin_available(android 34, *)) {
        if (AAudioStream_getHardwareFormat(s) == AAUDIO_FORMAT_PCM_I16) {
          AAudioStream_close(s);
          lastErr = AAUDIO_ERROR_INVALID_FORMAT;
          return false;
        }
      }
    }
    if (requireExactDevice && devId > 0 && actualDevId != 0 && actualDevId != devId) {
      AAudioStream_close(s);
      lastErr = AAUDIO_ERROR_UNAVAILABLE;
      return false;
    }

    inStream_ = s;
    inChannels_ = ch;
    inputFormat_ = parsedFmt;
    inputFormatActual_ = static_cast<int32_t>(actualFmt);
    inputDeviceIdActual_ = actualDevId;
    inputMMapUsed_ = mmapUsed;
    if (actualSharing == AAUDIO_SHARING_MODE_EXCLUSIVE) {
      inputExclusiveResult_ = 0;
    }
    inputPresetActual_ = 0;
    inputSessionId_ = 0;
    if (__builtin_available(android 28, *)) {
      inputPresetActual_ = AAudioStream_getInputPreset(s);
      const aaudio_session_id_t sid = AAudioStream_getSessionId(s);
      inputSessionId_ = sid > 0 ? static_cast<int32_t>(sid) : 0;
    }
    inputHardwareFormat_ = 0;
    if (__builtin_available(android 34, *)) {
      const aaudio_format_t hwFmt = AAudioStream_getHardwareFormat(s);
      inputHardwareFormat_ = hwFmt > 0 ? static_cast<int32_t>(hwFmt) : 0;
    }
    AMP_LOGI(
        "AAudio input opened dev=%d(req=%d) ch=%d sr=%d sharing=%s mmap=%d perf=%d preset=%d(req=%d) fmt=%d hwFmt=%d burst=%d cap=%d",
        inputDeviceIdActual_, devId, inChannels_, sampleRate,
        actualSharing == AAUDIO_SHARING_MODE_EXCLUSIVE ? "EXCL" : "SHARED",
        inputMMapUsed_ ? 1 : 0, static_cast<int>(actualPerf),
        inputPresetActual_, preset, inputFormatActual_, inputHardwareFormat_,
        AAudioStream_getFramesPerBurst(s),
        AAudioStream_getBufferCapacityInFrames(s));
    return true;
  };

  auto tryOpenHighResFormats = [&](int32_t devId, int32_t chReq, int32_t preset,
                                   aaudio_sharing_mode_t sharing,
                                   bool requireExclusive, bool requireMMap,
                                   bool requireExactDevice) -> bool {
    if (!preferHighRes) return false;
    if (__builtin_available(android 31, *)) {
      if (tryOpen(devId, chReq, preset, sharing, AAUDIO_FORMAT_PCM_I24_PACKED,
                  requireExclusive, requireMMap, requireExactDevice,
                  /*requireLowLatency=*/true)) {
        return true;
      }
      if (tryOpen(devId, chReq, preset, sharing, AAUDIO_FORMAT_PCM_I32,
                  requireExclusive, requireMMap, requireExactDevice,
                  /*requireLowLatency=*/true)) {
        return true;
      }
    }
    return false;
  };

  // 0. If the user explicitly selected an input preset, try MMAP EXCLUSIVE and
  // MMAP SHARED across the full mmapChannelLadder ({req, UNSPECIFIED, 2}) first
  // so 1-ch USB devices (e.g. RODE AI-1) still get MMAP when explicitly using
  // GENERIC/UNPROCESSED, then fall back to SHARED FastCapture on channelLadder.
  if (hasExplicitPreset) {
    const int32_t p = presets[0];
    for (int mc = 0; mc < mmapChannelSteps; ++mc) {
      const int32_t chReq = mmapChannelLadder[mc];
      if (tryOpen(deviceId, chReq, p, AAUDIO_SHARING_MODE_EXCLUSIVE,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/true,
                  /*requireMMap=*/false, /*requireExactDevice=*/true) ||
          tryOpenHighResFormats(deviceId, chReq, p,
                                AAUDIO_SHARING_MODE_EXCLUSIVE,
                                /*requireExclusive=*/true,
                                /*requireMMap=*/false,
                                /*requireExactDevice=*/true)) {
        return AAUDIO_OK;
      }
    }
    if (isMMapQuerySupported()) {
      for (int mc = 0; mc < mmapChannelSteps; ++mc) {
        const int32_t chReq = mmapChannelLadder[mc];
        if (tryOpen(deviceId, chReq, p, AAUDIO_SHARING_MODE_SHARED,
                    AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                    /*requireMMap=*/true, /*requireExactDevice=*/true) ||
            tryOpenHighResFormats(deviceId, chReq, p,
                                  AAUDIO_SHARING_MODE_SHARED,
                                  /*requireExclusive=*/false,
                                  /*requireMMap=*/true,
                                  /*requireExactDevice=*/true)) {
          return AAUDIO_OK;
        }
      }
    }
    for (int c = 0; c < channelSteps; ++c) {
      const int32_t chReq = channelLadder[c];
      if (tryOpenHighResFormats(deviceId, chReq, p, AAUDIO_SHARING_MODE_SHARED,
                                /*requireExclusive=*/false,
                                /*requireMMap=*/false,
                                /*requireExactDevice=*/true) ||
          tryOpen(deviceId, chReq, p, AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                  /*requireMMap=*/false, /*requireExactDevice=*/true) ||
          tryOpen(deviceId, chReq, p, AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_PCM_FLOAT, /*requireExclusive=*/false,
                  /*requireMMap=*/false, /*requireExactDevice=*/true)) {
        return AAUDIO_OK;
      }
    }
  }

  const int startIdx = hasExplicitPreset ? 1 : 0;

  // Phase 1: True hardware-native MMAP EXCLUSIVE across mmapChannelLadder
  // ({req, UNSPECIFIED, 2}) before falling back to SHARED.
  for (int mc = 0; mc < mmapChannelSteps; ++mc) {
    const int32_t chReq = mmapChannelLadder[mc];
    for (int p = startIdx; p < presetCount; ++p) {
      if (tryOpen(deviceId, chReq, presets[p], AAUDIO_SHARING_MODE_EXCLUSIVE,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/true,
                  /*requireMMap=*/false, /*requireExactDevice=*/true)) {
        return AAUDIO_OK;
      }
      if (p == startIdx &&
          tryOpenHighResFormats(deviceId, chReq, presets[p],
                                AAUDIO_SHARING_MODE_EXCLUSIVE,
                                /*requireExclusive=*/true,
                                /*requireMMap=*/false,
                                /*requireExactDevice=*/true)) {
        return AAUDIO_OK;
      }
    }
  }

  // Phase 2: True hardware-native MMAP SHARED across mmapChannelLadder.
  if (isMMapQuerySupported()) {
    for (int mc = 0; mc < mmapChannelSteps; ++mc) {
      const int32_t chReq = mmapChannelLadder[mc];
      for (int p = startIdx; p < presetCount; ++p) {
        if (tryOpen(deviceId, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                    AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                    /*requireMMap=*/true, /*requireExactDevice=*/true)) {
          return AAUDIO_OK;
        }
      }
    }
  }

  // Phase 3: SHARED FastCapture (high-res 24/32-bit -> UNSPECIFIED -> FLOAT)
  for (int c = 0; c < channelSteps; ++c) {
    const int32_t chReq = channelLadder[c];
    for (int p = startIdx; p < presetCount; ++p) {
      if (tryOpenHighResFormats(deviceId, chReq, presets[p],
                                AAUDIO_SHARING_MODE_SHARED,
                                /*requireExclusive=*/false,
                                /*requireMMap=*/false,
                                /*requireExactDevice=*/true) ||
          tryOpen(deviceId, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                  /*requireMMap=*/false, /*requireExactDevice=*/true) ||
          tryOpen(deviceId, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_PCM_FLOAT, /*requireExclusive=*/false,
                  /*requireMMap=*/false, /*requireExactDevice=*/true)) {
        return AAUDIO_OK;
      }
    }
  }

  // Phase 4: Last-resort relaxed device ID (e.g. stale ID during USB hotplug).
  if (deviceId > 0) {
    for (int c = 0; c < channelSteps; ++c) {
      const int32_t chReq = channelLadder[c];
      for (int p = 0; p < presetCount; ++p) {
        if (tryOpen(0, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                    AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                    /*requireMMap=*/false, /*requireExactDevice=*/false) ||
            tryOpen(0, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                    AAUDIO_FORMAT_PCM_FLOAT, /*requireExclusive=*/false,
                    /*requireMMap=*/false, /*requireExactDevice=*/false)) {
          return AAUDIO_OK;
        }
      }
    }
  }
  return lastErr;
}

void AndroidAudioEngine::closeStreamsLocked() {
  running_.store(false, std::memory_order_release);
  // CRITICAL (Oboe LiveEffect order): stop and close outStream_ FIRST because
  // AAudioStream_close(outStream_) blocks until any in-flight outputCallback
  // exits. Only then is it strictly race-free to stop/close inStream_ (which
  // outputCallback reads from) and release adpfSession_.
  if (outStream_) {
    AAudioStream_requestStop(outStream_);
    AAudioStream_close(outStream_);
    outStream_ = nullptr;
  }
  if (inStream_) {
    AAudioStream_requestStop(inStream_);
    AAudioStream_close(inStream_);
    inStream_ = nullptr;
  }
  if (adpfSession_) {
    if (__builtin_available(android 33, *)) {
      APerformanceHint_closeSession(adpfSession_);
    }
    adpfSession_ = nullptr;
  }
  adpfAttempted_.store(false, std::memory_order_release);
  adpfActive_.store(false, std::memory_order_release);
}

AndroidAudioStatus AndroidAudioEngine::start(bool liveInput,
                                             int32_t inputDeviceId,
                                             int32_t outputDeviceId,
                                             int32_t bufferFrames,
                                             int32_t requestedInputChannels,
                                             int32_t requestedInputPreset,
                                             int32_t inputFlags) {
  std::lock_guard<std::mutex> lock(controlMutex_);
  closeStreamsLocked();
  disconnected_.store(false, std::memory_order_release);
  lastErrorCode_.store(0, std::memory_order_relaxed);
  lastErrorMessage_.clear();
  liveInput_ = liveInput;
  inChannels_ = 0;
  inputPresetActual_ = 0;
  inputDeviceIdActual_ = 0;
  inputFormat_ = InputSampleFormat::PcmFloat;
  inputFormatActual_ = 0;
  inputHardwareFormat_ = 0;
  outputFormat_ = InputSampleFormat::PcmFloat;
  outputFormatActual_ = 0;
  outputHardwareFormat_ = 0;
  inputSessionId_ = 0;
  inputMMapUsed_ = false;
  outputMMapUsed_ = false;
  inputExclusiveResult_ = 0;
  outputExclusiveResult_ = 0;

  auto fail = [&](aaudio_result_t r, const std::string& what) {
    closeStreamsLocked();
    lastErrorCode_.store(static_cast<int32_t>(r), std::memory_order_relaxed);
    lastErrorMessage_ = what + ": " + resultText(r);
    AMP_LOGW("%s", lastErrorMessage_.c_str());
    return buildStatusLocked();
  };

  // 1. Output stream ALWAYS first, at the device-native rate.
  const bool allowExclusiveOut =
      (inputFlags & kInputFlagAllowExclusiveOutput) != 0;
  aaudio_result_t r = openOutput(outputDeviceId, bufferFrames, allowExclusiveOut);
  if (r != AAUDIO_OK) return fail(r, "Output stream open failed");
  sampleRate_ = AAudioStream_getSampleRate(outStream_);
  outChannels_ = std::max<int32_t>(1, AAudioStream_getChannelCount(outStream_));
  if (sampleRate_ <= 1000) {
    return fail(AAUDIO_ERROR_INVALID_RATE, "Output stream reported invalid rate");
  }
  const int32_t outCap = AAudioStream_getBufferCapacityInFrames(outStream_);

  // 2. Input stream locked to the output rate (live mode only).
  if (liveInput_) {
    r = openInput(inputDeviceId, sampleRate_, outCap, requestedInputChannels,
                  requestedInputPreset, inputFlags);
    if (r != AAUDIO_OK) return fail(r, "Input stream open failed");
  }

  // 3. Prepare DSP + synchronous full-duplex pull policy while BOTH streams
  // are still stopped.
  chain_->prepare(static_cast<double>(sampleRate_), kMaxDspBlockFrames);
  const int32_t outBurst = std::max<int32_t>(1, AAudioStream_getFramesPerBurst(outStream_));
  const int32_t inBurst =
      inStream_ ? std::max<int32_t>(1, AAudioStream_getFramesPerBurst(inStream_)) : 0;
  duplexPull_.reset(inBurst > 0 ? inBurst : outBurst, outBurst);
  lastCallbackNs_ = 0;
  pendingReset_.store(false, std::memory_order_relaxed);
  // Target 35% of one output burst duration (clamped 0.6-1.4 ms) so ADPF DVFS
  // keeps the audio RT thread on a fast core with >2x headroom for dual-NAM
  // callbacks instead of downclocking right up against the burst deadline.
  const double burstNs =
      (static_cast<double>(outBurst) / static_cast<double>(sampleRate_)) * 1e9;
  adpfTargetNs_ = std::clamp<int64_t>(
      static_cast<int64_t>(burstNs * 0.35), 600'000, 1'400'000);
  adpfAttempted_.store(false, std::memory_order_release);
  adpfActive_.store(false, std::memory_order_release);

  // 4. Start input first, then output (FullDuplexPullPolicy drains startup
  // backlog during the first output callbacks so capture starts fresh).
  const int32_t initialOutBuf = outBufferFramesTarget_;
  if (inStream_) {
    r = AAudioStream_requestStart(inStream_);
    if (r != AAUDIO_OK) return fail(r, "Input stream start failed");
  }
  running_.store(true, std::memory_order_release);
  r = AAudioStream_requestStart(outStream_);
  if (r != AAUDIO_OK) return fail(r, "Output stream start failed");

  AMP_LOGI(
      "AAudio started live=%d sr=%d inCh=%d outBurst=%d outBuf=%d inBurst=%d cushion=%d mmap=in:%d,out:%d adpfTargetUs=%lld",
      liveInput_ ? 1 : 0, sampleRate_, inChannels_, outBurst, initialOutBuf,
      inBurst, duplexPull_.cushionFrames(), inputMMapUsed_ ? 1 : 0,
      outputMMapUsed_ ? 1 : 0, static_cast<long long>(adpfTargetNs_ / 1000));
  return buildStatusLocked();
}

void AndroidAudioEngine::stop() {
  std::lock_guard<std::mutex> lock(controlMutex_);
  closeStreamsLocked();
}

AndroidAudioStatus AndroidAudioEngine::status() {
  std::lock_guard<std::mutex> lock(controlMutex_);
  return buildStatusLocked();
}

AndroidAudioStatus AndroidAudioEngine::buildStatusLocked() {
  AndroidAudioStatus s;
  s.running = running_.load(std::memory_order_acquire) && outStream_ != nullptr;
  s.liveInput = liveInput_ && inStream_ != nullptr;
  s.sampleRate = outStream_ ? sampleRate_ : 0;
  if (outStream_) {
    s.outputBurstFrames = AAudioStream_getFramesPerBurst(outStream_);
    s.outputBufferFrames = AAudioStream_getBufferSizeInFrames(outStream_);
    s.outputSharingExclusive =
        AAudioStream_getSharingMode(outStream_) == AAUDIO_SHARING_MODE_EXCLUSIVE;
    s.outputLowLatency = AAudioStream_getPerformanceMode(outStream_) ==
                         AAUDIO_PERFORMANCE_MODE_LOW_LATENCY;
    s.outputXRuns = std::max<int32_t>(0, AAudioStream_getXRunCount(outStream_));
    s.outputMMapUsed = outputMMapUsed_;
    s.measuredOutputLatencyMs =
        measureStreamLatencyMs(outStream_, /*isOutput=*/true, s.sampleRate);
  }
  if (inStream_) {
    s.inputChannels = inChannels_;
    s.inputBurstFrames = AAudioStream_getFramesPerBurst(inStream_);
    s.inputBufferFrames = AAudioStream_getBufferSizeInFrames(inStream_);
    s.inputSharingExclusive =
        AAudioStream_getSharingMode(inStream_) == AAUDIO_SHARING_MODE_EXCLUSIVE;
    s.inputLowLatency = AAudioStream_getPerformanceMode(inStream_) ==
                        AAUDIO_PERFORMANCE_MODE_LOW_LATENCY;
    s.inputPresetActual = inputPresetActual_;
    const int32_t liveDevId = AAudioStream_getDeviceId(inStream_);
    s.inputDeviceIdActual = liveDevId > 0 ? liveDevId : inputDeviceIdActual_;
    s.inputFormatActual = inputFormatActual_;
    s.inputHardwareFormat = inputHardwareFormat_;
    s.inputSessionId = inputSessionId_;
    s.inputXRuns = std::max<int32_t>(0, AAudioStream_getXRunCount(inStream_));
    s.inputMMapUsed = inputMMapUsed_;
    s.measuredInputLatencyMs =
        measureStreamLatencyMs(inStream_, /*isOutput=*/false, s.sampleRate);
  }
  s.adpfActive = adpfActive_.load(std::memory_order_acquire);
  s.ringUnderruns = static_cast<int32_t>(duplexPull_.underrunCount());
  s.ringOverruns = static_cast<int32_t>(duplexPull_.overrunCount());
  s.outputFormatActual = outputFormatActual_;
  s.outputHardwareFormat = outputHardwareFormat_;
  s.mmapQuerySupported = isMMapQuerySupported();
  s.inputExclusiveResult = inputExclusiveResult_;
  s.outputExclusiveResult = outputExclusiveResult_;
  if (s.sampleRate > 0) {
    if (s.liveInput && s.measuredInputLatencyMs > 0.1 &&
        s.measuredOutputLatencyMs > 0.1) {
      s.estimatedRoundTripLatencyMs =
          s.measuredInputLatencyMs + s.measuredOutputLatencyMs;
    } else if (s.liveInput && s.measuredOutputLatencyMs > 0.1) {
      // Output hardware timestamp is valid while non-MMAP input timestamp is
      // unavailable: report true measured output latency plus input burst +
      // pull cushion rather than hiding real output latency behind a small
      // buffer-only formula.
      const double estInMs =
          static_cast<double>(duplexPull_.cushionFrames() +
                              std::max<int32_t>(0, s.inputBurstFrames)) *
          1000.0 / static_cast<double>(s.sampleRate);
      s.estimatedRoundTripLatencyMs = s.measuredOutputLatencyMs + estInMs;
    } else if (!s.liveInput && s.measuredOutputLatencyMs > 0.1) {
      s.estimatedRoundTripLatencyMs = s.measuredOutputLatencyMs;
    } else {
      double frames = static_cast<double>(s.outputBufferFrames);
      if (s.liveInput) {
        frames += static_cast<double>(duplexPull_.cushionFrames());
      }
      s.estimatedRoundTripLatencyMs =
          frames * 1000.0 / static_cast<double>(s.sampleRate);
    }
  }
  const int32_t err = lastErrorCode_.load(std::memory_order_relaxed);
  s.errorCode = err;
  s.errorMessage = lastErrorMessage_;
  if (disconnected_.load(std::memory_order_acquire) && s.errorMessage.empty()) {
    s.errorMessage = "Stream disconnected: " + resultText(err);
  }
  return s;
}

bool AndroidAudioEngine::prepareChain(double sampleRate, int32_t maxBlockSize) {
  std::lock_guard<std::mutex> lock(controlMutex_);
  if (running_.load(std::memory_order_acquire)) {
    AMP_LOGW("prepare() ignored while AAudio streams are live");
    return false;
  }
  chain_->prepare(sampleRate, maxBlockSize);
  return true;
}

void AndroidAudioEngine::resetChain() {
  std::lock_guard<std::mutex> lock(controlMutex_);
  if (running_.load(std::memory_order_acquire)) {
    pendingReset_.store(true, std::memory_order_release);
  } else {
    chain_->reset();
  }
}

bool AndroidAudioEngine::processOffline(const float* inL, const float* inR,
                                        float* outL, float* outR,
                                        int32_t frames) {
  std::lock_guard<std::mutex> lock(controlMutex_);
  if (running_.load(std::memory_order_acquire)) return false;
  chain_->processStereo(inL, inR, outL, outR, frames);
  return true;
}

// MARK: - RT callbacks

aaudio_data_callback_result_t AndroidAudioEngine::outputCallback(
    AAudioStream* /*stream*/, void* userData, void* audioData, int32_t numFrames) {
  auto* self = static_cast<AndroidAudioEngine*>(userData);
  return self->onOutput(audioData, numFrames);
}

void AndroidAudioEngine::errorCallback(AAudioStream* /*stream*/, void* userData,
                                       aaudio_result_t error) {
  // NEVER close/stop streams here: Kotlin polls isAudioStreamDisconnected()
  // and runs the debounced teardown/rebuild state machine off this thread.
  auto* self = static_cast<AndroidAudioEngine*>(userData);
  self->lastErrorCode_.store(static_cast<int32_t>(error), std::memory_order_relaxed);
  self->disconnected_.store(true, std::memory_order_release);
}

aaudio_data_callback_result_t AndroidAudioEngine::onOutput(void* out,
                                                           int32_t numFrames) {
  if (out == nullptr || numFrames <= 0) return AAUDIO_CALLBACK_RESULT_CONTINUE;

  // Bind the one-time ADPF session BEFORE sampling `t0` so its initial Binder
  // IPC never pollutes `renderMaxUs`, `overrunCount`, or the first ADPF work
  // duration report.
  const bool didInitAdpf = !adpfAttempted_.exchange(true, std::memory_order_acq_rel);
  if (didInitAdpf) {
    if (__builtin_available(android 33, *)) {
      if (auto* mgr = APerformanceHint_getManager()) {
        const int32_t tid = static_cast<int32_t>(gettid());
        adpfSession_ = APerformanceHint_createSession(mgr, &tid, 1, adpfTargetNs_);
        if (adpfSession_ != nullptr) {
          adpfActive_.store(true, std::memory_order_release);
        }
      }
    }
  }

  const uint64_t t0 = nowNs();
  const uint64_t gapNs = (!didInitAdpf && lastCallbackNs_) ? (t0 - lastCallbackNs_) : 0;
  lastCallbackNs_ = t0;

  if (pendingReset_.exchange(false, std::memory_order_acq_rel)) chain_->reset();

  const int32_t outCh = outChannels_;
  const bool live = liveInput_ && inStream_ != nullptr;
  uint64_t pullNs = 0;
  int32_t pullStatus = 0;

  auto handleInputReadError = [&](int32_t readErr) {
    pullStatus = std::max(pullStatus, 2);
    if (!running_.load(std::memory_order_acquire)) return;
    const bool fatal =
        readErr == AAUDIO_ERROR_DISCONNECTED ||
        readErr == AAUDIO_ERROR_NO_SERVICE ||
        readErr == AAUDIO_ERROR_INVALID_STATE ||
        AAudioStream_getState(inStream_) == AAUDIO_STREAM_STATE_DISCONNECTED;
    if (fatal) {
      lastErrorCode_.store(readErr, std::memory_order_relaxed);
      disconnected_.store(true, std::memory_order_release);
    }
  };

  auto readInputFn = [this](void* dst, int32_t maxFrames) -> int32_t {
    return static_cast<int32_t>(
        AAudioStream_read(inStream_, dst, maxFrames, 0));
  };
  auto availInputFn = [this]() -> int64_t {
    return AAudioStream_getFramesWritten(inStream_) -
           AAudioStream_getFramesRead(inStream_);
  };

  // Run Drain / Cushion / Backlog-Trim ONCE per callback (even when numFrames
  // exceeds kMaxDspBlockFrames and requires multiple DSP chunks).
  bool callbackSilent = false;
  if (live) {
    const uint64_t p0 = nowNs();
    int32_t prepErr = 0;
    const auto prepOutcome = duplexPull_.beginCallback(
        numFrames, inputFormat_, inChannels_, rawInBytes_, kMaxDspBlockFrames,
        readInputFn, availInputFn, &prepErr);
    pullNs += nowNs() - p0;
    if (prepOutcome == FullDuplexPullPolicy::PullOutcome::Priming) {
      callbackSilent = true;
    } else if (prepOutcome == FullDuplexPullPolicy::PullOutcome::Error) {
      callbackSilent = true;
      handleInputReadError(prepErr);
    }
  }

  int32_t done = 0;
  while (done < numFrames) {
    const int32_t n = std::min(numFrames - done, kMaxDspBlockFrames);
    bool silent = callbackSilent;
    if (live && !callbackSilent) {
      const uint64_t p0 = nowNs();
      int32_t readErr = 0;
      const auto outcome = duplexPull_.readChunk(
          inputFormat_, inChannels_, rawInBytes_, kMaxDspBlockFrames, outInL_,
          outInR_, n, readInputFn, &readErr);
      pullNs += nowNs() - p0;
      if (outcome == FullDuplexPullPolicy::PullOutcome::Priming) {
        silent = true;
      } else if (outcome == FullDuplexPullPolicy::PullOutcome::Underrun) {
        pullStatus = std::max(pullStatus, 1);
      } else if (outcome == FullDuplexPullPolicy::PullOutcome::Error) {
        silent = true;
        callbackSilent = true;
        handleInputReadError(readErr);
      }
    }
    if (silent) {
      std::fill_n(outL_, n, 0.0f);
      std::fill_n(outR_, n, 0.0f);
    } else {
      chain_->processStereo(live ? outInL_ : nullptr, live ? outInR_ : nullptr,
                            outL_, outR_, n);
    }
    interleaveStereoFloatToOutput(outputFormat_, outL_, outR_, n, outCh, out,
                                  done);
    done += n;
  }

  // Adaptive Oboe-style LatencyTuner: after a short startup settle window,
  // expand output buffer by 1 burst only if an actual output XRun occurs.
  if (outLatencyTunerEnabled_ && outStream_ != nullptr) {
    if (outTunerIdleCountdown_ > 0) {
      --outTunerIdleCountdown_;
      if (outTunerIdleCountdown_ == 0) {
        lastOutXRuns_ = std::max<int32_t>(0, AAudioStream_getXRunCount(outStream_));
      }
    } else {
      const int32_t xruns = std::max<int32_t>(0, AAudioStream_getXRunCount(outStream_));
      if (xruns > lastOutXRuns_) {
        lastOutXRuns_ = xruns;
        if (outBufferFramesTarget_ < outMaxTuneFrames_) {
          const int32_t nextTarget =
              std::min(outMaxTuneFrames_, outBufferFramesTarget_ + outBurst_);
          const aaudio_result_t setRes =
              AAudioStream_setBufferSizeInFrames(outStream_, nextTarget);
          if (setRes > outBufferFramesTarget_) {
            outBufferFramesTarget_ = static_cast<int32_t>(setRes);
          } else {
            // Stream clamped buffer size (e.g. fixed MMAP ring) or errored:
            // disable tuner to avoid retrying on every future XRun.
            outLatencyTunerEnabled_ = false;
          }
          if (outBufferFramesTarget_ >= outMaxTuneFrames_) {
            outLatencyTunerEnabled_ = false;
          }
        }
      }
    }
  }

  const uint64_t renderNs = nowNs() - t0;
  // Normalize ADPF work duration to a full output burst and skip tiny
  // wrap-around callbacks (< 50% of burst, matching Oboe) so partial 64-frame
  // callbacks never fool DVFS into downclocking the audio core.
  if (adpfSession_ != nullptr && outBurst_ > 0 && numFrames * 2 >= outBurst_) {
    if (__builtin_available(android 33, *)) {
      const double scaler =
          static_cast<double>(outBurst_) / static_cast<double>(numFrames);
      const int64_t normalizedNs = std::max<int64_t>(
          1, static_cast<int64_t>(static_cast<double>(renderNs) * scaler));
      APerformanceHint_reportActualWorkDuration(adpfSession_, normalizedNs);
    }
  }
  chain_->recordRenderCallbackTiming(numFrames, renderNs, pullNs, pullStatus, gapNs);
  return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

}  // namespace miniplayer::amp

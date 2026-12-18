#include "AndroidAudioEngine.h"

#include <android/log.h>
#include <android/performance_hint.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstring>
#include <vector>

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

}  // namespace

AndroidAudioEngine::AndroidAudioEngine(AmpSignalChain* chain)
    : chain_(chain), ring_(std::make_unique<StereoSpscRingBuffer>()) {}

AndroidAudioEngine::~AndroidAudioEngine() { stop(); }

// MARK: - Stream setup

aaudio_result_t AndroidAudioEngine::openOutput(int32_t deviceId,
                                               int32_t bufferFrames) {
  AAudioStreamBuilder* b = nullptr;
  aaudio_result_t r = AAudio_createStreamBuilder(&b);
  if (r != AAUDIO_OK || b == nullptr) return r != AAUDIO_OK ? r : AAUDIO_ERROR_INTERNAL;
  AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_OUTPUT);
  AAudioStreamBuilder_setDeviceId(b, deviceId > 0 ? deviceId : AAUDIO_UNSPECIFIED);
  AAudioStreamBuilder_setFormat(b, AAUDIO_FORMAT_PCM_FLOAT);
  AAudioStreamBuilder_setChannelCount(b, 2);
  // Never force 48 kHz on SHARED + LOW_LATENCY: let AudioFlinger pick the
  // hardware mixer rate so the stream stays FastMixer-eligible.
  AAudioStreamBuilder_setSampleRate(b, AAUDIO_UNSPECIFIED);
  AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
  AAudioStreamBuilder_setSharingMode(b, AAUDIO_SHARING_MODE_SHARED);
  if (__builtin_available(android 28, *)) {
    AAudioStreamBuilder_setUsage(b, AAUDIO_USAGE_MEDIA);
    AAudioStreamBuilder_setContentType(b, AAUDIO_CONTENT_TYPE_MUSIC);
  }
  if (__builtin_available(android 29, *)) {
    AAudioStreamBuilder_setAllowedCapturePolicy(b, AAUDIO_ALLOW_CAPTURE_BY_ALL);
  }
  AAudioStreamBuilder_setDataCallback(b, &AndroidAudioEngine::outputCallback, this);
  AAudioStreamBuilder_setErrorCallback(b, &AndroidAudioEngine::errorCallback, this);
  r = AAudioStreamBuilder_openStream(b, &outStream_);
  AAudioStreamBuilder_delete(b);
  if (r != AAUDIO_OK) {
    outStream_ = nullptr;
    return r;
  }
  if (AAudioStream_getFormat(outStream_) != AAUDIO_FORMAT_PCM_FLOAT) {
    AAudioStream_close(outStream_);
    outStream_ = nullptr;
    return AAUDIO_ERROR_INVALID_FORMAT;
  }
  const int32_t burst = std::max<int32_t>(1, AAudioStream_getFramesPerBurst(outStream_));
  const int32_t cap = std::max<int32_t>(burst, AAudioStream_getBufferCapacityInFrames(outStream_));
  const int32_t target = std::clamp(std::max(burst * 2, bufferFrames), burst, cap);
  AAudioStream_setBufferSizeInFrames(outStream_, target);
  return AAUDIO_OK;
}

aaudio_result_t AndroidAudioEngine::openInput(int32_t deviceId,
                                              int32_t sampleRate,
                                              int32_t requestedChannels,
                                              int32_t requestedPreset,
                                              int32_t inputFlags) {
  const int32_t req = std::clamp(requestedChannels, 1, 16);
  std::array<int32_t, 2> channelLadder{req, 1};
  const int channelSteps = (req == 1) ? 1 : 2;
  const bool preferHighRes = (inputFlags & kInputFlagPreferHighRes) != 0;
  const bool unprocessedUnsupported =
      (inputFlags & kInputFlagUnprocessedUnsupported) != 0;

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

  const bool hasExplicitPreset = requestedPreset > 0 && isPresetSupportedOnApi(requestedPreset);
  if (hasExplicitPreset) {
    pushPresetUnique(requestedPreset);
  }
  if (unprocessedUnsupported) {
    // When the HAL does not advertise PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED,
    // AOSP silently remaps UNPROCESSED to DEFAULT (with OEM mic boost/AGC).
    // Prefer low-latency / CDD-no-AGC presets first in Auto mode.
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_PERFORMANCE);
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_RECOGNITION);
    pushPresetUnique(AAUDIO_INPUT_PRESET_UNPROCESSED);
    pushPresetUnique(AAUDIO_INPUT_PRESET_GENERIC);
    pushPresetUnique(AAUDIO_INPUT_PRESET_CAMCORDER);
  } else {
    pushPresetUnique(AAUDIO_INPUT_PRESET_UNPROCESSED);
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_PERFORMANCE);
    pushPresetUnique(AAUDIO_INPUT_PRESET_VOICE_RECOGNITION);
    pushPresetUnique(AAUDIO_INPUT_PRESET_GENERIC);
    pushPresetUnique(AAUDIO_INPUT_PRESET_CAMCORDER);
  }
  pushPresetUnique(kNoPreset);

  aaudio_result_t lastErr = AAUDIO_ERROR_UNAVAILABLE;

  auto tryOpen = [&](int32_t devId, int32_t chReq, int32_t preset,
                     aaudio_sharing_mode_t sharing, aaudio_format_t reqFmt,
                     bool requireExclusive, bool requireExactDevice,
                     bool allocateSessionId,
                     bool requireLowLatency = false) -> bool {
    AAudioStreamBuilder* b = nullptr;
    aaudio_result_t r = AAudio_createStreamBuilder(&b);
    if (r != AAUDIO_OK || b == nullptr) {
      lastErr = (r != AAUDIO_OK) ? r : AAUDIO_ERROR_INTERNAL;
      return false;
    }
    AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_INPUT);
    AAudioStreamBuilder_setDeviceId(b, devId > 0 ? devId : AAUDIO_UNSPECIFIED);
    AAudioStreamBuilder_setFormat(b, reqFmt);
    AAudioStreamBuilder_setChannelCount(b, chReq);
    AAudioStreamBuilder_setSampleRate(b, sampleRate);
    AAudioStreamBuilder_setPerformanceMode(b, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    AAudioStreamBuilder_setSharingMode(b, sharing);
    if (preset != kNoPreset) {
      if (__builtin_available(android 28, *)) {
        AAudioStreamBuilder_setInputPreset(b, preset);
      }
    }
    // Never request a session ID on EXCLUSIVE MMAP attempts (requesting one
    // forces legacy AudioFlinger). On SHARED AudioFlinger streams, allocating
    // a session ID lets Kotlin explicitly disable OEM AGC/NS/AEC AudioEffects
    // and inspect active AudioRecordingConfiguration effects.
    if (allocateSessionId && !requireExclusive) {
      if (__builtin_available(android 28, *)) {
        AAudioStreamBuilder_setSessionId(b, AAUDIO_SESSION_ID_ALLOCATE);
      }
    }
    AAudioStreamBuilder_setDataCallback(b, &AndroidAudioEngine::inputCallback, this);
    AAudioStreamBuilder_setErrorCallback(b, &AndroidAudioEngine::errorCallback, this);
    AAudioStream* s = nullptr;
    r = AAudioStreamBuilder_openStream(b, &s);
    AAudioStreamBuilder_delete(b);
    if (r != AAUDIO_OK || s == nullptr) {
      lastErr = (r != AAUDIO_OK) ? r : AAUDIO_ERROR_INTERNAL;
      return false;
    }

    const bool rateOk = AAudioStream_getSampleRate(s) == sampleRate;
    const aaudio_format_t actualFmt = AAudioStream_getFormat(s);
    const InputSampleFormat parsedFmt = toInputSampleFormat(actualFmt);
    const int32_t ch = AAudioStream_getChannelCount(s);
    const aaudio_sharing_mode_t actualSharing = AAudioStream_getSharingMode(s);
    const aaudio_performance_mode_t actualPerf = AAudioStream_getPerformanceMode(s);
    const int32_t actualDevId = AAudioStream_getDeviceId(s);

    if (!rateOk || !isSupportedInputFormat(parsedFmt) || ch < 1) {
      AAudioStream_close(s);
      lastErr = rateOk ? AAUDIO_ERROR_INVALID_FORMAT : AAUDIO_ERROR_INVALID_RATE;
      return false;
    }
    if (requireExclusive && actualSharing != AAUDIO_SHARING_MODE_EXCLUSIVE) {
      // AAudio can silently downgrade EXCLUSIVE -> SHARED (e.g. when the HAL
      // requires AudioFlinger format conversion or rejects the preset on MMAP).
      // Reject here so earlier phases keep hunting for a true MMAP EXCLUSIVE
      // path before falling back to SHARED.
      AAudioStream_close(s);
      lastErr = AAUDIO_ERROR_UNAVAILABLE;
      return false;
    }
    if (requireLowLatency && actualPerf != AAUDIO_PERFORMANCE_MODE_LOW_LATENCY) {
      // Avoid silently accepting a high-latency buffered AudioRecord fallback
      // when probing explicit 24/32-bit formats; let UNSPECIFIED keep FastCapture.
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
        "AAudio input opened dev=%d(req=%d) ch=%d sr=%d sharing=%s perf=%d preset=%d(req=%d) fmt=%d hwFmt=%d sid=%d burst=%d",
        inputDeviceIdActual_, devId, inChannels_, sampleRate,
        actualSharing == AAUDIO_SHARING_MODE_EXCLUSIVE ? "EXCL" : "SHARED",
        static_cast<int>(actualPerf),
        inputPresetActual_, preset, inputFormatActual_, inputHardwareFormat_,
        inputSessionId_, AAudioStream_getFramesPerBurst(s));
    return true;
  };

  auto tryOpenHighResFormats = [&](int32_t devId, int32_t chReq, int32_t preset,
                                   aaudio_sharing_mode_t sharing,
                                   bool requireExclusive,
                                   bool requireExactDevice,
                                   bool allocateSessionId) -> bool {
    if (!preferHighRes) return false;
    if (__builtin_available(android 31, *)) {
      // Requesting native 24-bit/32-bit PCM on class-compliant USB interfaces
      // avoids AudioFlinger 16-bit RecordThread downconversion (`hw=I16`) where
      // OEM 16-bit voice/mic AGC effects often attach. Require LOW_LATENCY and
      // non-I16 hardware format so we never silently downgrade FastCapture.
      if (tryOpen(devId, chReq, preset, sharing, AAUDIO_FORMAT_PCM_I24_PACKED,
                  requireExclusive, requireExactDevice, allocateSessionId,
                  /*requireLowLatency=*/true)) {
        return true;
      }
      if (tryOpen(devId, chReq, preset, sharing, AAUDIO_FORMAT_PCM_I32,
                  requireExclusive, requireExactDevice, allocateSessionId,
                  /*requireLowLatency=*/true)) {
        return true;
      }
    }
    return false;
  };

  // 0. If the user explicitly selected an input preset, try that preset across
  // all channel counts on the requested device (MMAP EXCLUSIVE -> SHARED
  // high-res/native with session ID -> SHARED float -> SHARED no-session)
  // before falling back to other presets.
  if (hasExplicitPreset) {
    const int32_t p = presets[0];
    for (int c = 0; c < channelSteps; ++c) {
      const int32_t chReq = channelLadder[c];
      if (tryOpen(deviceId, chReq, p, AAUDIO_SHARING_MODE_EXCLUSIVE,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/true,
                  /*requireExactDevice=*/true, /*allocateSessionId=*/false) ||
          tryOpenHighResFormats(deviceId, chReq, p,
                                AAUDIO_SHARING_MODE_EXCLUSIVE,
                                /*requireExclusive=*/true,
                                /*requireExactDevice=*/true,
                                /*allocateSessionId=*/false)) {
        return AAUDIO_OK;
      }
      if (tryOpenHighResFormats(deviceId, chReq, p, AAUDIO_SHARING_MODE_SHARED,
                                /*requireExclusive=*/false,
                                /*requireExactDevice=*/true,
                                /*allocateSessionId=*/true) ||
          tryOpen(deviceId, chReq, p, AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                  /*requireExactDevice=*/true, /*allocateSessionId=*/true) ||
          tryOpen(deviceId, chReq, p, AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_PCM_FLOAT, /*requireExclusive=*/false,
                  /*requireExactDevice=*/true, /*allocateSessionId=*/true) ||
          tryOpen(deviceId, chReq, p, AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                  /*requireExactDevice=*/true, /*allocateSessionId=*/false)) {
        return AAUDIO_OK;
      }
    }
  }

  const int startIdx = hasExplicitPreset ? 1 : 0;

  // 1-3. Exhaust all channel steps on the requested deviceId BEFORE ever
  // dropping deviceId (prevents a 2-ch USB interface from silently falling back
  // to the built-in stereo mic array before trying 1-ch on the USB interface).
  for (int c = 0; c < channelSteps; ++c) {
    const int32_t chReq = channelLadder[c];

    // Phase 1: True hardware-native MMAP EXCLUSIVE (bypasses AudioFlinger
    // RecordThread OEM mic-gain/AGC effects when supported by the USB HAL).
    for (int p = startIdx; p < presetCount; ++p) {
      if (tryOpen(deviceId, chReq, presets[p], AAUDIO_SHARING_MODE_EXCLUSIVE,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/true,
                  /*requireExactDevice=*/true, /*allocateSessionId=*/false)) {
        return AAUDIO_OK;
      }
      if (p == startIdx &&
          tryOpenHighResFormats(deviceId, chReq, presets[p],
                                AAUDIO_SHARING_MODE_EXCLUSIVE,
                                /*requireExclusive=*/true,
                                /*requireExactDevice=*/true,
                                /*allocateSessionId=*/false)) {
        return AAUDIO_OK;
      }
    }

    // Phase 2: SHARED with allocated session ID (so Kotlin can disable
    // AutomaticGainControl / NoiseSuppressor / AcousticEchoCanceler and inspect
    // active AudioRecordingConfiguration), preferring 24/32-bit native USB PCM
    // before falling back to UNSPECIFIED / PCM_FLOAT.
    for (int p = startIdx; p < presetCount; ++p) {
      if (tryOpenHighResFormats(deviceId, chReq, presets[p],
                                AAUDIO_SHARING_MODE_SHARED,
                                /*requireExclusive=*/false,
                                /*requireExactDevice=*/true,
                                /*allocateSessionId=*/true)) {
        return AAUDIO_OK;
      }
      if (tryOpen(deviceId, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                  /*requireExactDevice=*/true, /*allocateSessionId=*/true)) {
        return AAUDIO_OK;
      }
    }

    // Phase 3: SHARED with explicit PCM_FLOAT (with session ID), then safety
    // fallback without session ID in case an OEM HAL rejects session allocation
    // on a USB device.
    for (int p = startIdx; p < presetCount; ++p) {
      if (tryOpen(deviceId, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_PCM_FLOAT, /*requireExclusive=*/false,
                  /*requireExactDevice=*/true, /*allocateSessionId=*/true)) {
        return AAUDIO_OK;
      }
      if (tryOpen(deviceId, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                  AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                  /*requireExactDevice=*/true, /*allocateSessionId=*/false)) {
        return AAUDIO_OK;
      }
    }
  }

  // Phase 4: Last-resort relaxed device ID (only after every channel count and
  // preset failed on explicit deviceId, e.g. stale ID during USB hotplug).
  if (deviceId > 0) {
    for (int c = 0; c < channelSteps; ++c) {
      const int32_t chReq = channelLadder[c];
      for (int p = 0; p < presetCount; ++p) {
        if (tryOpen(0, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                    AAUDIO_FORMAT_UNSPECIFIED, /*requireExclusive=*/false,
                    /*requireExactDevice=*/false, /*allocateSessionId=*/true) ||
            tryOpen(0, chReq, presets[p], AAUDIO_SHARING_MODE_SHARED,
                    AAUDIO_FORMAT_PCM_FLOAT, /*requireExclusive=*/false,
                    /*requireExactDevice=*/false, /*allocateSessionId=*/false)) {
          return AAUDIO_OK;
        }
      }
    }
  }
  return lastErr;
}

void AndroidAudioEngine::closeStreamsLocked() {
  running_.store(false, std::memory_order_release);
  if (outStream_) AAudioStream_requestStop(outStream_);
  if (inStream_) AAudioStream_requestStop(inStream_);
  if (outStream_) {
    // AAudioStream_close blocks until any in-flight outputCallback exits, so
    // releasing adpfSession_ right afterward is strictly race-free.
    AAudioStream_close(outStream_);
    outStream_ = nullptr;
  }
  if (inStream_) {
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
  inputSessionId_ = 0;

  auto fail = [&](aaudio_result_t r, const std::string& what) {
    closeStreamsLocked();
    lastErrorCode_.store(static_cast<int32_t>(r), std::memory_order_relaxed);
    lastErrorMessage_ = what + ": " + resultText(r);
    AMP_LOGW("%s", lastErrorMessage_.c_str());
    return buildStatusLocked();
  };

  // 1. Output stream ALWAYS first, at the device-native rate.
  aaudio_result_t r = openOutput(outputDeviceId, bufferFrames);
  if (r != AAUDIO_OK) return fail(r, "Output stream open failed");
  sampleRate_ = AAudioStream_getSampleRate(outStream_);
  outChannels_ = std::max<int32_t>(1, AAudioStream_getChannelCount(outStream_));
  if (sampleRate_ <= 1000) return fail(AAUDIO_ERROR_INVALID_RATE, "Output stream reported invalid rate");

  // 2. Input stream locked to the output rate (live mode only).
  if (liveInput_) {
    r = openInput(inputDeviceId, sampleRate_, requestedInputChannels,
                  requestedInputPreset, inputFlags);
    if (r != AAUDIO_OK) return fail(r, "Input stream open failed");
  }

  // 3. Prepare DSP + ring while BOTH streams are still stopped.
  chain_->prepare(static_cast<double>(sampleRate_), kMaxDspBlockFrames);
  const int32_t outBurst = std::max<int32_t>(1, AAudioStream_getFramesPerBurst(outStream_));
  const int32_t inBurst =
      inStream_ ? std::max<int32_t>(1, AAudioStream_getFramesPerBurst(inStream_)) : 0;
  const int32_t targetPrime = std::clamp(std::max(inBurst, outBurst), 64, 512);
  const int32_t maxFill = targetPrime * 2 + std::max(outBurst, 256);
  ring_->reset(static_cast<uint32_t>(targetPrime), static_cast<uint32_t>(maxFill));
  lastCallbackNs_ = 0;
  pendingReset_.store(false, std::memory_order_relaxed);
  // Target 70% of one output burst duration so ADPF keeps DVFS headroom above
  // dual-NAM callback spikes without burning peak clock unnecessarily.
  adpfTargetNs_ = std::max<int64_t>(
      1'000'000,
      static_cast<int64_t>((static_cast<double>(outBurst) / static_cast<double>(sampleRate_)) *
                           1e9 * 0.70));
  adpfAttempted_.store(false, std::memory_order_release);
  adpfActive_.store(false, std::memory_order_release);

  // 4. Start input first (so the ring fills), then output.
  if (inStream_) {
    r = AAudioStream_requestStart(inStream_);
    if (r != AAUDIO_OK) return fail(r, "Input stream start failed");
  }
  running_.store(true, std::memory_order_release);
  r = AAudioStream_requestStart(outStream_);
  if (r != AAUDIO_OK) return fail(r, "Output stream start failed");

  AMP_LOGI("AAudio started live=%d sr=%d inCh=%d outBurst=%d inBurst=%d prime=%d adpfTargetUs=%lld",
           liveInput_ ? 1 : 0, sampleRate_, inChannels_, outBurst, inBurst, targetPrime,
           static_cast<long long>(adpfTargetNs_ / 1000));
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
  }
  s.adpfActive = adpfActive_.load(std::memory_order_acquire);
  s.ringUnderruns = static_cast<int32_t>(ring_->underrunCount());
  s.ringOverruns = static_cast<int32_t>(ring_->overrunCount());
  if (s.sampleRate > 0) {
    double frames = static_cast<double>(s.outputBufferFrames);
    if (s.liveInput) {
      frames += static_cast<double>(s.inputBurstFrames) +
                static_cast<double>(ring_->targetPrimeFrames());
    }
    s.estimatedRoundTripLatencyMs = frames * 1000.0 / static_cast<double>(s.sampleRate);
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
  return self->onOutput(static_cast<float*>(audioData), numFrames);
}

aaudio_data_callback_result_t AndroidAudioEngine::inputCallback(
    AAudioStream* /*stream*/, void* userData, void* audioData, int32_t numFrames) {
  auto* self = static_cast<AndroidAudioEngine*>(userData);
  return self->onInput(audioData, numFrames);
}

void AndroidAudioEngine::errorCallback(AAudioStream* /*stream*/, void* userData,
                                       aaudio_result_t error) {
  // NEVER close/stop streams here: Kotlin polls isAudioStreamDisconnected()
  // and runs the debounced teardown/rebuild state machine off this thread.
  auto* self = static_cast<AndroidAudioEngine*>(userData);
  self->lastErrorCode_.store(static_cast<int32_t>(error), std::memory_order_relaxed);
  self->disconnected_.store(true, std::memory_order_release);
}

aaudio_data_callback_result_t AndroidAudioEngine::onInput(const void* in,
                                                          int32_t numFrames) {
  if (in == nullptr || numFrames <= 0) return AAUDIO_CALLBACK_RESULT_CONTINUE;
  const int32_t ch = std::max<int32_t>(1, inChannels_);
  int32_t done = 0;
  while (done < numFrames) {
    const int32_t n = std::min(numFrames - done, kMaxDspBlockFrames);
    if (deinterleaveInputToStereoFloat(inputFormat_, in, done, n, ch, inL_, inR_)) {
      ring_->write(inL_, inR_, static_cast<uint32_t>(n));
    }
    done += n;
  }
  return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

aaudio_data_callback_result_t AndroidAudioEngine::onOutput(float* out,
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
  int32_t done = 0;
  while (done < numFrames) {
    const int32_t n = std::min(numFrames - done, kMaxDspBlockFrames);
    bool silent = false;
    if (live) {
      const uint64_t p0 = nowNs();
      const auto res = ring_->pullForOutput(outInL_, outInR_, static_cast<uint32_t>(n));
      pullNs += nowNs() - p0;
      if (res == StereoSpscRingBuffer::PullResult::Priming) {
        silent = true;
      } else if (res == StereoSpscRingBuffer::PullResult::Underrun) {
        pullStatus = 1;
      }
    }
    if (silent) {
      std::fill_n(outL_, n, 0.0f);
      std::fill_n(outR_, n, 0.0f);
    } else {
      chain_->processStereo(live ? outInL_ : nullptr, live ? outInR_ : nullptr,
                            outL_, outR_, n);
    }
    float* dst = out + static_cast<size_t>(done) * outCh;
    if (outCh == 2) {
      for (int32_t i = 0; i < n; ++i) {
        dst[2 * i] = outL_[i];
        dst[2 * i + 1] = outR_[i];
      }
    } else if (outCh == 1) {
      for (int32_t i = 0; i < n; ++i) dst[i] = 0.5f * (outL_[i] + outR_[i]);
    } else {
      for (int32_t i = 0; i < n; ++i) {
        float* f = dst + static_cast<size_t>(i) * outCh;
        f[0] = outL_[i];
        f[1] = outR_[i];
        for (int32_t c = 2; c < outCh; ++c) f[c] = 0.0f;
      }
    }
    done += n;
  }
  const uint64_t renderNs = nowNs() - t0;
  if (adpfSession_ != nullptr) {
    if (__builtin_available(android 33, *)) {
      APerformanceHint_reportActualWorkDuration(
          adpfSession_, std::max<int64_t>(1, static_cast<int64_t>(renderNs)));
    }
  }
  chain_->recordRenderCallbackTiming(numFrames, renderNs, pullNs, pullStatus, gapNs);
  return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

}  // namespace miniplayer::amp

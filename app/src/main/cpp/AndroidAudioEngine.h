#ifndef MINIPLAYER_AMP_DSP_ANDROID_AUDIO_ENGINE_H_
#define MINIPLAYER_AMP_DSP_ANDROID_AUDIO_ENGINE_H_

#include <aaudio/AAudio.h>

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>

#include "AmpSignalChain.h"
#include "PcmInputConvert.h"
#include "StereoSpscRingBuffer.h"

struct APerformanceHintSession;

namespace miniplayer::amp {

/// Snapshot of the AAudio host state (mirrors Kotlin `NativeAudioStatus`).
struct AndroidAudioStatus {
  bool running = false;
  bool liveInput = false;
  int32_t sampleRate = 0;
  int32_t inputChannels = 0;
  int32_t inputBurstFrames = 0;
  int32_t outputBurstFrames = 0;
  int32_t inputBufferFrames = 0;
  int32_t outputBufferFrames = 0;
  bool inputSharingExclusive = false;
  bool outputSharingExclusive = false;
  bool inputLowLatency = false;
  bool outputLowLatency = false;
  int32_t inputPresetActual = 0;
  int32_t inputXRuns = 0;
  int32_t outputXRuns = 0;
  int32_t ringUnderruns = 0;
  int32_t ringOverruns = 0;
  double estimatedRoundTripLatencyMs = 0.0;
  int32_t errorCode = 0;
  std::string errorMessage;
  int32_t inputDeviceIdActual = 0;
  int32_t inputFormatActual = 0;
  int32_t inputHardwareFormat = 0;
  bool adpfActive = false;
  int32_t inputSessionId = 0;
};

/// Direct NDK AAudio host for `AmpSignalChain`:
///   * Live full-duplex: SHARED + LOW_LATENCY output (opened FIRST at the
///     device-native rate) + input locked to that rate (hardware-native
///     EXCLUSIVE MMAP first across FLOAT/I32/I24/I16 -> SHARED fallback,
///     honoring requested preset or UNPROCESSED -> GENERIC -> VOICE_PERFORMANCE
///     -> VOICE_RECOGNITION -> default ladder, exact device ID verification)
///     bridged by a lock-free SPSC ring.
///   * ADPF (`APerformanceHintSession`, API 33+) bound to the output RT thread
///     so DVFS keeps the audio callback on a high-clock core under dual-NAM
///     loads.
///   * Offline DI audition: output-only stream (no mic permission needed).
/// RT callbacks are strictly allocation-free and lock-free and process in
/// chunks of at most `kMaxDspBlockFrames`.
class AndroidAudioEngine {
 public:
  static constexpr int32_t kMaxDspBlockFrames = 1024;
  static constexpr int32_t kInputFlagPreferHighRes = 1 << 0;
  static constexpr int32_t kInputFlagUnprocessedUnsupported = 1 << 1;

  explicit AndroidAudioEngine(AmpSignalChain* chain);
  ~AndroidAudioEngine();

  AndroidAudioEngine(const AndroidAudioEngine&) = delete;
  AndroidAudioEngine& operator=(const AndroidAudioEngine&) = delete;

  /// Opens + prepares + starts streams. Any running streams are stopped first.
  /// `requestedInputPreset`: 0 = Auto ladder, or an explicit
  /// `AAUDIO_INPUT_PRESET_*` constant (e.g. 9=UNPROCESSED, 1=GENERIC,
  /// 10=VOICE_PERFORMANCE, 6=VOICE_RECOGNITION, 5=CAMCORDER).
  /// `inputFlags`: bitmask of `kInputFlag*`.
  AndroidAudioStatus start(bool liveInput, int32_t inputDeviceId,
                           int32_t outputDeviceId, int32_t bufferFrames,
                           int32_t requestedInputChannels,
                           int32_t requestedInputPreset = 0,
                           int32_t inputFlags = 0);
  void stop();

  bool isRunning() const { return running_.load(std::memory_order_acquire); }
  bool isDisconnected() const {
    return disconnected_.load(std::memory_order_acquire);
  }
  AndroidAudioStatus status();

  /// Prepares the DSP chain only while streams are stopped. Returns false
  /// (and leaves the chain untouched) when streams are live.
  bool prepareChain(double sampleRate, int32_t maxBlockSize);
  /// Resets DSP state; deferred to the audio thread while streams are live.
  void resetChain();
  /// Deterministic offline render; returns false (output untouched) while
  /// streams are live so RT and offline renders never race on DSP state.
  bool processOffline(const float* inL, const float* inR, float* outL,
                      float* outR, int32_t frames);

 private:
  static aaudio_data_callback_result_t outputCallback(AAudioStream* stream,
                                                      void* userData,
                                                      void* audioData,
                                                      int32_t numFrames);
  static aaudio_data_callback_result_t inputCallback(AAudioStream* stream,
                                                     void* userData,
                                                     void* audioData,
                                                     int32_t numFrames);
  static void errorCallback(AAudioStream* stream, void* userData,
                            aaudio_result_t error);

  aaudio_data_callback_result_t onOutput(float* out, int32_t numFrames);
  aaudio_data_callback_result_t onInput(const void* in, int32_t numFrames);

  aaudio_result_t openOutput(int32_t deviceId, int32_t bufferFrames);
  aaudio_result_t openInput(int32_t deviceId, int32_t sampleRate,
                            int32_t requestedChannels,
                            int32_t requestedPreset, int32_t inputFlags);
  void closeStreamsLocked();
  AndroidAudioStatus buildStatusLocked();

  AmpSignalChain* chain_;
  std::mutex controlMutex_;

  AAudioStream* outStream_ = nullptr;
  AAudioStream* inStream_ = nullptr;

  std::atomic<bool> running_{false};
  std::atomic<bool> disconnected_{false};
  std::atomic<int32_t> lastErrorCode_{0};
  std::atomic<bool> pendingReset_{false};
  bool liveInput_ = false;
  int32_t sampleRate_ = 0;
  int32_t outChannels_ = 2;
  int32_t inChannels_ = 0;
  int32_t inputPresetActual_ = 0;
  int32_t inputDeviceIdActual_ = 0;
  InputSampleFormat inputFormat_ = InputSampleFormat::PcmFloat;
  int32_t inputFormatActual_ = 0;
  int32_t inputHardwareFormat_ = 0;
  int32_t inputSessionId_ = 0;
  std::string lastErrorMessage_;

  // ADPF session (created on first outputCallback, closed in closeStreamsLocked
  // strictly AFTER outStream_ is closed).
  APerformanceHintSession* adpfSession_ = nullptr;
  int64_t adpfTargetNs_ = 0;
  std::atomic<bool> adpfAttempted_{false};
  std::atomic<bool> adpfActive_{false};

  // Output-thread-owned state.
  uint64_t lastCallbackNs_ = 0;
  alignas(64) float outInL_[kMaxDspBlockFrames] = {};
  float outInR_[kMaxDspBlockFrames] = {};
  float outL_[kMaxDspBlockFrames] = {};
  float outR_[kMaxDspBlockFrames] = {};
  // Input-thread-owned state.
  alignas(64) float inL_[kMaxDspBlockFrames] = {};
  float inR_[kMaxDspBlockFrames] = {};

  std::unique_ptr<StereoSpscRingBuffer> ring_;
};

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_ANDROID_AUDIO_ENGINE_H_

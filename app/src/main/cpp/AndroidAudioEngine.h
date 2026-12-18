#ifndef MINIPLAYER_AMP_DSP_ANDROID_AUDIO_ENGINE_H_
#define MINIPLAYER_AMP_DSP_ANDROID_AUDIO_ENGINE_H_

#include <aaudio/AAudio.h>

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>

#include "AmpSignalChain.h"
#include "FullDuplexPull.h"
#include "PcmInputConvert.h"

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
  bool inputMMapUsed = false;
  bool outputMMapUsed = false;
  double measuredInputLatencyMs = 0.0;
  double measuredOutputLatencyMs = 0.0;
  int32_t outputFormatActual = 0;
  int32_t outputHardwareFormat = 0;
  bool mmapQuerySupported = false;
  int32_t inputExclusiveResult = 0;
  int32_t outputExclusiveResult = 0;
  bool directUsbActive = false;
  int32_t directUsbUacVersion = 0;
  int32_t directUsbPacketsPerUrb = 0;
  int32_t directUsbIsoErrors = 0;
};

/// Direct NDK AAudio host for `AmpSignalChain`:
///   * Live full-duplex (Oboe `FullDuplexStream` pattern): SHARED + LOW_LATENCY
///     output (opened FIRST at device-native rate with `AAUDIO_SESSION_ID_NONE`
///     so MMAP SHARED is permitted, plus adaptive XRun LatencyTuner) driving
///     non-blocking `AAudioStream_read(..., 0)` from the input stream directly
///     inside `outputCallback` (eliminating intermediate SPSC ring latency and
///     second RT thread hops).
///   * Input negotiation prefers MMAP EXCLUSIVE -> MMAP SHARED -> high-res
///     24/32-bit -> FastCapture SHARED, always with `AAUDIO_SESSION_ID_NONE` so
///     Android never disqualifies MMAP, and defaults USB interfaces to `GENERIC`
///     first in Auto mode to bypass OEM MEMS-gain / -0.5 dBFS soft-limiter
///     `UNPROCESSED` HAL profiles.
///   * ADPF (`APerformanceHintSession`, API 33+) bound to the output RT thread
///     with an aggressive 35% burst target (0.6-1.4 ms) so DVFS keeps ample
///     headroom under dual-NAM loads.
///   * Offline DI audition: output-only stream (no mic permission needed).
/// RT callbacks are strictly allocation-free and lock-free and process in
/// chunks of at most `kMaxDspBlockFrames`.
class AndroidAudioEngine {
 public:
  static constexpr int32_t kMaxDspBlockFrames = 1024;
  static constexpr int32_t kMaxInputChannels = 16;
  static constexpr int32_t kInputFlagPreferHighRes = 1 << 0;
  static constexpr int32_t kInputFlagUnprocessedUnsupported = 1 << 1;
  static constexpr int32_t kInputFlagUsbDevice = 1 << 2;
  static constexpr int32_t kInputFlagAllowExclusiveOutput = 1 << 3;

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
  static void errorCallback(AAudioStream* stream, void* userData,
                            aaudio_result_t error);

  aaudio_data_callback_result_t onOutput(void* out, int32_t numFrames);

  aaudio_result_t openOutput(int32_t deviceId, int32_t bufferFrames,
                             bool allowExclusive);
  aaudio_result_t openInput(int32_t deviceId, int32_t sampleRate,
                            int32_t outCapacityFrames,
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
  int32_t outBurst_ = 192;
  int32_t inChannels_ = 0;
  int32_t inputPresetActual_ = 0;
  int32_t inputDeviceIdActual_ = 0;
  InputSampleFormat inputFormat_ = InputSampleFormat::PcmFloat;
  int32_t inputFormatActual_ = 0;
  int32_t inputHardwareFormat_ = 0;
  InputSampleFormat outputFormat_ = InputSampleFormat::PcmFloat;
  int32_t outputFormatActual_ = 0;
  int32_t outputHardwareFormat_ = 0;
  int32_t inputSessionId_ = 0;
  bool inputMMapUsed_ = false;
  bool outputMMapUsed_ = false;
  int32_t inputExclusiveResult_ = 0;
  int32_t outputExclusiveResult_ = 0;
  std::string lastErrorMessage_;

  // Output LatencyTuner state (output-thread owned while running).
  bool outLatencyTunerEnabled_ = false;
  int32_t outBufferFramesTarget_ = 0;
  int32_t outMaxTuneFrames_ = 0;
  int32_t outTunerIdleCountdown_ = 0;
  int32_t lastOutXRuns_ = 0;

  // ADPF session (created on first outputCallback, closed in closeStreamsLocked
  // strictly AFTER outStream_ is closed).
  APerformanceHintSession* adpfSession_ = nullptr;
  int64_t adpfTargetNs_ = 0;
  std::atomic<bool> adpfAttempted_{false};
  std::atomic<bool> adpfActive_{false};

  // Output-thread-owned state (zero RT allocations).
  uint64_t lastCallbackNs_ = 0;
  FullDuplexPullPolicy duplexPull_;
  alignas(64) uint8_t rawInBytes_[kMaxDspBlockFrames * kMaxInputChannels * 4] = {};
  alignas(64) float outInL_[kMaxDspBlockFrames] = {};
  float outInR_[kMaxDspBlockFrames] = {};
  float outL_[kMaxDspBlockFrames] = {};
  float outR_[kMaxDspBlockFrames] = {};
};

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_ANDROID_AUDIO_ENGINE_H_

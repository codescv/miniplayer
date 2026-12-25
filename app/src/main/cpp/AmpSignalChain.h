#ifndef MINIPLAYER_AMP_DSP_AMP_SIGNAL_CHAIN_H_
#define MINIPLAYER_AMP_DSP_AMP_SIGNAL_CHAIN_H_

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "NamModelEngine.h"

namespace miniplayer::amp {

namespace detail {
/// Portable precomputed-twiddle 512-point real FFT (256-point complex FFT +
/// real-signal pack/unpack). Exposed for host unit tests only.
///
/// Forward: exact unscaled DFT of `in512`. Output uses the packed split layout
/// `re[0] = X[0] (DC)`, `im[0] = X[256] (Nyquist)`, `re/im[k] = X[k]` for
/// k = 1..255.
void realFft512Forward(const float* in512, float* outRe256, float* outIm256);
/// Inverse: consumes the packed layout above and writes `512 * x[n]` (i.e. the
/// unscaled inverse; callers bake `1 / 512` into one operand). `inRe256` /
/// `inIm256` are not modified.
void realFft512Inverse(const float* inRe256, const float* inIm256,
                       float* out512);
}  // namespace detail

enum class InputChannelMode : int {
  Channel1 = 0,
  Channel2 = 1,
  StereoSum = 2,
};

enum class DriveMode : int {
  BuiltInTS808 = 0,
  BuiltInCleanBoost = 1,
  PedalNam = 2,
  BuiltInBD2 = 3,
  BuiltInRAT = 4,
};

enum class AuditionSource : int {
  LiveInput = 0,
  BuiltInJRock = 1,
  BuiltInBlues = 2,
  BuiltInClean = 3,
  RecordedDI = 4,
  BuiltInLead = 5,
};

struct AmpChainParams {
  // Global / I/O
  bool monitorEnabled = false;
  bool tunerMute = false;
  InputChannelMode inputChannel = InputChannelMode::Channel1;
  float interfaceDbu =
      10.0f;  // e.g. Audient iD14 MKII = +10 dBu, RODE AI-1 = +12 dBu
  bool calibrateToModel =
      false;  // Apply (interfaceDbu - model.inputLevelDbu) when metadata exists
  float inputGainDb = 0.0f;       // -36 .. +24 dB
  float masterGainLinear = 1.0f;  // Guitar output mix level (0.0 .. 1.5)
  AuditionSource auditionSource = AuditionSource::LiveInput;
  bool recordDI = false;

  // Noise Gate
  bool gateEnabled = true;
  float gateThresholdDb = -52.0f;  // -80 .. -20 dB
  float gateReleaseMs = 90.0f;     // 30 .. 400 ms

  // Drive (Multi-Mode: Built-in TS808/BD-2/RAT/Boost or Pedal NAM)
  bool driveEnabled = false;
  DriveMode driveMode = DriveMode::BuiltInTS808;
  float driveAmount = 0.45f;     // 0 .. 1 (DSP mode)
  float driveTone = 0.55f;       // 0 .. 1 (DSP mode)
  float driveLevelDb = 0.0f;     // -12 .. +12 dB (all modes)
  float pedalNamInputDb = 0.0f;  // -18 .. +18 dB (Pedal NAM mode)
  float pedalNamMix = 1.0f;      // 0 .. 1 dry/wet blend (Pedal NAM mode)
  float pedalNamTone = 0.5f;     // 0 .. 1 post-pedal tilt EQ (0.5 = flat)

  // NAM Amp Head
  bool ampEnabled = true;
  float ampInputTrimDb = 0.0f;  // -24 .. +24 dB
  float ampOutputDb = 0.0f;     // -24 .. +24 dB
  float ampSlimRatio = 1.0f;    // 0 .. 1 (A2 slimmable models)

  // IR Cabinet
  bool cabEnabled = true;
  float cabHpfHz = 85.0f;    // 20 .. 250 Hz
  float cabLpfHz = 8500.0f;  // 3000 .. 16000 Hz
  bool cabSteepLpf = false;  // true = 48 dB/oct (4-stage), false = 12 dB/oct
  float cabLevelDb = 0.0f;   // -12 .. +12 dB

  // Post Compressor & 4-Band EQ
  bool eqEnabled = true;
  float eqBassDb = 0.0f;      // -12 .. +12 dB
  float eqMidDb = 0.0f;       // -12 .. +12 dB
  float eqTrebleDb = 0.0f;    // -12 .. +12 dB
  float eqPresenceDb = 0.0f;  // -12 .. +12 dB
  bool compEnabled = false;
  float compThresholdDb = -18.0f;  // -36 .. 0 dB
  float compRatio = 3.0f;          // 1 .. 8

  // Space (Stereo Delay + Stereo Plate/Room Reverb)
  bool spaceEnabled = true;
  bool delayEnabled = true;
  bool delayPingPong = true;
  float delayTimeMs = 236.8f;   // 40 .. 1000 ms
  float delayFeedback = 0.30f;  // 0 .. 0.85
  float delayToneHz = 4200.0f;  // 1500 .. 10000 Hz
  float delayMix = 0.14f;       // 0 .. 0.80

  bool reverbEnabled = true;
  float reverbDecay = 0.55f;    // 0.1 .. 0.92
  float reverbDamping = 0.45f;  // 0.05 .. 0.95
  float reverbMix = 0.16f;      // 0 .. 0.80

  // Arrangement section trim (0 dB / center pan when unused)
  float sectionLevelOffsetDb = 0.0f;  // -12 .. +12 dB
  float sectionPan = 0.0f;            // -1.0 (L) .. +1.0 (R)
};

struct AmpMetersSnapshot {
  float inputPeakLinear = 0.0f;
  float inputRmsLinear = 0.0f;
  bool inputClipped = false;
  float outputPeakLinear = 0.0f;
  float outputRmsLinear = 0.0f;
  bool limiterActive = false;
  float recordedDISeconds = 0.0f;
  bool isRecordingDI = false;
  float rawInputPeakLinear = 0.0f;
  float rawInputRmsLinear = 0.0f;
};

struct TunerReading {
  bool valid = false;
  float frequencyHz = 0.0f;
  int midiNote = 0;
  float centsOffset = 0.0f;
  float confidence = 0.0f;
};

/// Lock-free real-time render performance and dropout diagnostics snapshot.
struct AmpRenderTelemetrySnapshot {
  // Windowed metrics (cleared on `drainRenderTelemetry()`).
  uint64_t callbackCount = 0;
  int32_t minFrames = 0;
  int32_t maxFrames = 0;
  int32_t lastFrames = 0;
  uint64_t renderTotalNs = 0;
  uint64_t renderMaxNs = 0;
  uint64_t pullTotalNs = 0;
  uint64_t pullMaxNs = 0;
  uint64_t processMaxNs = 0;
  uint64_t pedalNamMaxNs = 0;
  uint64_t ampNamMaxNs = 0;
  uint64_t cabIrMaxNs = 0;
  uint64_t maxCallbackGapNs = 0;
  uint32_t overrunCount = 0;
  uint32_t nearOverrunCount = 0;
  uint32_t lateGapCount = 0;
  uint32_t pullErrorCount = 0;
  int32_t lastPullStatus = 0;
  uint32_t xfadeCallbacks = 0;

  // Current DSP state.
  double sampleRate = 48000.0;
  bool ampLoaded = false;
  bool pedalLoaded = false;
  bool cabLoaded = false;
  bool ampResampling = false;
  bool pedalResampling = false;
  int32_t irTailPartitions = 0;
  bool dspOptimized = false;

  // Cumulative lifetime metrics (cleared only on `resetRenderTelemetry()`).
  uint64_t lifetimeCallbacks = 0;
  uint64_t lifetimeOverruns = 0;
  uint64_t lifetimeLateGaps = 0;
  uint64_t lifetimePullErrors = 0;
  uint64_t lifetimeMaxRenderNs = 0;
  uint64_t lifetimeMaxGapNs = 0;
};

/// Zero-latency hybrid direct-head (256 taps) + uniform partitioned
/// overlap-save FFT (B=256, N=512) cabinet impulse response convolver.
class IrCabinetConvolver {
 public:
  static constexpr int kHeadSize = 256;
  static constexpr int kBlockSize = 256;
  static constexpr int kFftSize = 512;
  static constexpr int kMaxPartitions =
      48;  // 48 * 256 = 12,288 samples (~256 ms @ 48 kHz)

  IrCabinetConvolver();
  ~IrCabinetConvolver();

  /// Loads a mono impulse response (already at `hostSampleRate`, trimmed to <=
  /// 12288 samples).
  bool loadImpulse(const std::vector<float>& irSamples);
  /// Loads a `.wav` file (16/24/32 PCM or 32-bit float, mono/stereo) and
  /// resamples to `hostSampleRate`.
  bool loadWavFile(const std::string& filePath, double hostSampleRate,
                   std::string* errorOut = nullptr);
  /// Loads from raw WAV bytes in memory.
  bool loadWavBytes(const uint8_t* data, size_t size, double hostSampleRate,
                    std::string* errorOut = nullptr);

  void reset();
  void process(const float* input, float* output, int numFrames);
  int lengthSamples() const { return totalLength_; }
  int tailPartitionCount() const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  int totalLength_ = 0;
};

/// Complete real-time guitar signal chain with lock-free hot model/IR swapping
/// (20 ms crossfade).
class AmpSignalChain {
 public:
  AmpSignalChain(double sampleRate = 48000.0, int maxBlockSize = 1024);
  ~AmpSignalChain();

  void prepare(double sampleRate, int maxBlockSize);
  void reset();

  /// Thread-safe parameter update from UI thread (wait-free seqlock).
  void updateParams(const AmpChainParams& params);

  /// Loads and hot-swaps the Amp NAM model (call from background thread).
  /// Both `stageCompensationDb` and the model's NAM `-18 dB` loudness
  /// normalization (`metadata.loudness`) are baked atomically into each
  /// `SampleRateAdaptedNam` so switching amp models or Gear Family stages
  /// stays volume-matched across the 20 ms crossfade with zero transient
  /// spikes or dropouts.
  bool loadAmpNamFile(const std::string& path, NamMetadata* outMeta = nullptr,
                      std::string* err = nullptr,
                      float stageCompensationDb = 0.0f);
  bool loadAmpNamJson(const std::string& jsonText,
                      NamMetadata* outMeta = nullptr,
                      std::string* err = nullptr,
                      float stageCompensationDb = 0.0f);
  /// Zero-copy in-memory loader for bundled `.nam` assets (raw UTF-8 bytes).
  bool loadAmpNamJsonBytes(const uint8_t* data, size_t size,
                           NamMetadata* outMeta = nullptr,
                           std::string* err = nullptr,
                           float stageCompensationDb = 0.0f);
  void clearAmpNam();

  /// Loads and hot-swaps the Pedal NAM model for Drive block's Pedal NAM mode
  /// (call from background thread).
  bool loadPedalNamFile(const std::string& path, NamMetadata* outMeta = nullptr,
                        std::string* err = nullptr,
                        float stageCompensationDb = 0.0f);
  bool loadPedalNamJson(const std::string& jsonText,
                        NamMetadata* outMeta = nullptr,
                        std::string* err = nullptr,
                        float stageCompensationDb = 0.0f);
  bool loadPedalNamJsonBytes(const uint8_t* data, size_t size,
                             NamMetadata* outMeta = nullptr,
                             std::string* err = nullptr,
                             float stageCompensationDb = 0.0f);
  void clearPedalNam();

  /// Loads and hot-swaps the Cabinet IR `.wav` file (call from background
  /// thread).
  bool loadCabIrFile(const std::string& path, std::string* err = nullptr);
  bool loadCabIrWavBytes(const uint8_t* data, size_t size,
                         std::string* err = nullptr);
  bool loadCabIrSamples(const std::vector<float>& samples);
  void clearCabIr();

  /// Loads and hot-swaps a real studio DI audition WAV loop for a built-in
  /// audition slot (call from background thread).
  bool loadAuditionSampleFile(AuditionSource source, const std::string& path,
                              std::string* err = nullptr);
  bool loadAuditionSampleWavBytes(AuditionSource source, const uint8_t* data,
                                  size_t size, std::string* err = nullptr);

  /// Requests audio thread to flush delay & reverb tails on next render block
  /// (used when arrangement sections specify `mute_tail = true`).
  void clearSpaceTails();

  /// Reclaims retired models/IRs off the audio thread. Call periodically from
  /// UI/background thread.
  void collectGarbage();

  /// Clears user-recorded DI loop.
  void clearRecordedDI();

  /// Real-time render entry point (strictly zero-allocation, zero-lock).
  /// `inL` / `inR` may be nullptr when auditioning built-in DI riffs.
  void processStereo(const float* inL, const float* inR, float* outL,
                     float* outR, int numFrames);

  /// Reads latest atomic meters (also resets peak/clip latches when `resetClip`
  /// is true).
  AmpMetersSnapshot readMeters(bool resetClip = false);

  /// Runs YIN chromatic pitch detection off the audio thread on the latest
  /// ring-buffer snapshot.
  TunerReading computeTunerReading();

  /// Records outer CoreAudio render-callback timings (strictly lock-free,
  /// RT-safe).
  void recordRenderCallbackTiming(int32_t frames, uint64_t renderNs,
                                  uint64_t pullNs, int32_t pullStatus,
                                  uint64_t gapNs);

  /// Drains windowed render telemetry atomically and returns the snapshot.
  AmpRenderTelemetrySnapshot drainRenderTelemetry();

  /// Peeks current render telemetry without resetting windowed counters.
  AmpRenderTelemetrySnapshot peekRenderTelemetry() const;

  /// Resets both windowed and lifetime render telemetry counters.
  void resetRenderTelemetry();

  double sampleRate() const { return sampleRate_; }

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  double sampleRate_ = 48000.0;
};

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_AMP_SIGNAL_CHAIN_H_

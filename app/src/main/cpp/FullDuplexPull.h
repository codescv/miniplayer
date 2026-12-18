#ifndef MINIPLAYER_AMP_DSP_FULL_DUPLEX_PULL_H_
#define MINIPLAYER_AMP_DSP_FULL_DUPLEX_PULL_H_

#include <algorithm>
#include <atomic>
#include <cstdint>

#include "PcmInputConvert.h"

namespace miniplayer::amp {

/// Oboe-style synchronous full-duplex input pull policy driven directly from
/// the output RT callback via non-blocking `AAudioStream_read(..., 0)`.
///
/// Split into:
///   * `beginCallback(totalCallbackFrames, ...)`: runs ONCE per output callback
///     (even when `totalCallbackFrames > kMaxDspBlockFrames` requires multiple
///     DSP chunks) to handle `Drain`, `Cushion`, and clock-drift backlog trim.
///   * `readChunk(chunkFrames, ...)`: runs per chunk inside the callback loop
///     with a single immediate non-blocking wrap-around retry, deinterleaving,
///     and 16-sample underrun fade + re-cushioning.
///
/// Strictly lock-free and allocation-free on the audio RT thread.
class FullDuplexPullPolicy {
 public:
  static constexpr uint32_t kUnderrunFadeSamples = 16;
  static constexpr int32_t kMaxDrainCallbacks = 12;
  static constexpr int32_t kMaxDrainReadsPerCallback = 32;
  static constexpr int32_t kMaxTrimReadsPerCallback = 16;

  enum class Phase : int {
    Drain = 0,
    Cushion = 1,
    Running = 2,
  };

  enum class PullOutcome : int {
    Priming = 0,   // Drain or Cushion phase: output should remain silent
    Ok = 1,        // Ready / full `chunkFrames` deinterleaved into outL / outR
    Underrun = 2,  // Partial/empty input: faded + zero-padded, re-cushioning
    Error = 3,     // Negative error code returned from input stream read
  };

  void reset(int32_t inBurstFrames, int32_t outBurstFrames) {
    inBurst_ = std::max<int32_t>(1, inBurstFrames);
    outBurst_ = std::max<int32_t>(1, outBurstFrames);
    maxBurst_ = std::max(inBurst_, outBurst_);
    // Never clamp below maxBurst_ so large-burst fallbacks (e.g. 960f/1024f)
    // can satisfy their cushion without looping on underruns.
    cushionFrames_ = std::clamp<int32_t>(maxBurst_, 64, 4096);
    // Keep room for `cushionFrames_ + outBurst_` before read plus one extra
    // producer burst + jitter margin before trimming clock-drift backlog.
    maxBacklogFrames_ = cushionFrames_ + outBurst_ + maxBurst_ + 64;
    phase_ = Phase::Drain;
    drainCallbacks_ = 0;
    cushionCallbacks_ = 0;
    sawInputData_ = false;
    underruns_.store(0, std::memory_order_relaxed);
    overruns_.store(0, std::memory_order_relaxed);
    lastBacklogFrames_.store(0, std::memory_order_relaxed);
  }

  int32_t cushionFrames() const { return cushionFrames_; }
  int32_t maxBacklogFrames() const { return maxBacklogFrames_; }
  Phase phase() const { return phase_; }
  uint32_t underrunCount() const {
    return underruns_.load(std::memory_order_relaxed);
  }
  uint32_t overrunCount() const {
    return overruns_.load(std::memory_order_relaxed);
  }
  int32_t lastBacklogFrames() const {
    return lastBacklogFrames_.load(std::memory_order_relaxed);
  }

  /// Runs ONCE at the start of an output callback before chunked `readChunk()`
  /// calls. Returns `Ok` when the caller should proceed to read
  /// `totalCallbackFrames`, `Priming` when output should be silenced, or
  /// `Error` on a negative input read error.
  template <typename ReadFn, typename AvailFn>
  PullOutcome beginCallback(int32_t totalCallbackFrames, InputSampleFormat fmt,
                            int32_t inChannels, uint8_t* rawScratchBytes,
                            int32_t rawScratchMaxFrames,
                            ReadFn&& readNonBlocking, AvailFn&& availableFrames,
                            int32_t* outErrorCode = nullptr) {
    if (outErrorCode) *outErrorCode = 0;
    if (totalCallbackFrames <= 0 || rawScratchMaxFrames <= 0 ||
        inChannels <= 0) {
      return PullOutcome::Priming;
    }
    if (sampleBytesForFormat(fmt) <= 0) {
      return PullOutcome::Error;
    }

    const int32_t effectiveCushion =
        std::max(cushionFrames_, totalCallbackFrames);
    const int64_t keepBeforeRead =
        static_cast<int64_t>(effectiveCushion) +
        static_cast<int64_t>(totalCallbackFrames);
    const int64_t effectiveMaxBacklog =
        keepBeforeRead + static_cast<int64_t>(std::max(maxBurst_, totalCallbackFrames)) + 64;

    if (phase_ == Phase::Drain) {
      bool drainedToZero = false;
      const int32_t drainChunk = std::min<int32_t>(
          rawScratchMaxFrames, std::max<int32_t>(totalCallbackFrames, inBurst_));
      for (int32_t iter = 0; iter < kMaxDrainReadsPerCallback; ++iter) {
        const int32_t r = readNonBlocking(rawScratchBytes, drainChunk);
        if (r < 0) {
          if (outErrorCode) *outErrorCode = r;
          return PullOutcome::Error;
        }
        if (r == 0) {
          drainedToZero = true;
          break;
        }
        sawInputData_ = true;
        // Keep looping on partial reads (`0 < r < drainChunk`) because AAudio
        // shared FIFOs can split reads across ring wrap-around boundaries.
      }
      ++drainCallbacks_;
      if ((sawInputData_ && drainedToZero) ||
          drainCallbacks_ >= kMaxDrainCallbacks) {
        phase_ = Phase::Cushion;
        cushionCallbacks_ = 0;
      }
      return PullOutcome::Priming;
    }

    if (phase_ == Phase::Cushion) {
      ++cushionCallbacks_;
      const int64_t avail = availableFrames();
      if (avail > 0) {
        lastBacklogFrames_.store(
            static_cast<int32_t>(std::min<int64_t>(avail, 100000)),
            std::memory_order_relaxed);
      }
      // Require enough frames buffered BEFORE this callback's read so that
      // `>= inBurst` (when `inBurst > outBurst`) or `>= min(inBurst, callback)`
      // remains AFTER reading `totalCallbackFrames`. Without this margin,
      // mismatched bursts (e.g. 240f USB input vs 192f output) exit Cushion on
      // the first 240f burst, leave only 48f, and immediately underrun 4 ms
      // later before the next 5 ms USB burst arrives.
      const int32_t postReadSafety =
          (inBurst_ > outBurst_) ? inBurst_ : std::min(inBurst_, totalCallbackFrames);
      const int32_t startThreshold =
          std::max(effectiveCushion, totalCallbackFrames + postReadSafety);
      const int32_t minCushionCalls =
          std::max<int32_t>(1, (startThreshold + outBurst_ - 1) / outBurst_);
      const bool readyByCounter = avail >= startThreshold;
      const bool readyByTime = cushionCallbacks_ > minCushionCalls;
      if (!readyByCounter && !readyByTime) {
        return PullOutcome::Priming;
      }
      phase_ = Phase::Running;
    }

    // Running: bound backlog against clock drift / scheduling hitches.
    // Keep at least `effectiveCushion + totalCallbackFrames` frames BEFORE this
    // callback's read so `effectiveCushion` remains AFTER reading, preventing
    // post-trim underruns on the very next callback.
    const int64_t availBefore = availableFrames();
    if (availBefore >= 0) {
      lastBacklogFrames_.store(
          static_cast<int32_t>(std::min<int64_t>(availBefore, 100000)),
          std::memory_order_relaxed);
    }
    const int64_t trimTrigger =
        std::max<int64_t>(effectiveMaxBacklog, keepBeforeRead + 1);
    if (availBefore > trimTrigger) {
      const int64_t excess64 = availBefore - keepBeforeRead;
      int32_t toDiscard = static_cast<int32_t>(
          std::min<int64_t>(excess64, static_cast<int64_t>(rawScratchMaxFrames) *
                                          kMaxTrimReadsPerCallback));
      bool trimmedAny = false;
      for (int32_t iter = 0; iter < kMaxTrimReadsPerCallback && toDiscard > 0;
           ++iter) {
        const int32_t chunk = std::min(toDiscard, rawScratchMaxFrames);
        const int32_t r = readNonBlocking(rawScratchBytes, chunk);
        if (r < 0) {
          if (outErrorCode) *outErrorCode = r;
          return PullOutcome::Error;
        }
        if (r == 0) break;
        trimmedAny = true;
        toDiscard -= r;
      }
      if (trimmedAny) {
        overruns_.fetch_add(1, std::memory_order_relaxed);
      }
    }

    return PullOutcome::Ok;
  }

  /// Reads and deinterleaves one chunk (`<= rawScratchMaxFrames`) after
  /// `beginCallback()` returned `PullOutcome::Ok`.
  template <typename ReadFn>
  PullOutcome readChunk(InputSampleFormat fmt, int32_t inChannels,
                        uint8_t* rawScratchBytes, int32_t rawScratchMaxFrames,
                        float* outL, float* outR, int32_t chunkFrames,
                        ReadFn&& readNonBlocking,
                        int32_t* outErrorCode = nullptr) {
    if (outErrorCode) *outErrorCode = 0;
    if (chunkFrames <= 0 || rawScratchMaxFrames <= 0 || inChannels <= 0) {
      return PullOutcome::Priming;
    }
    const int32_t ch = std::max<int32_t>(1, inChannels);
    const int32_t bytesPerFrame = sampleBytesForFormat(fmt) * ch;
    if (bytesPerFrame <= 0) {
      std::fill_n(outL, chunkFrames, 0.0f);
      std::fill_n(outR, chunkFrames, 0.0f);
      return PullOutcome::Error;
    }

    // Read `chunkFrames` with one immediate non-blocking retry to stitch AAudio
    // internal ring-buffer wrap-around splits cleanly.
    const int32_t target = std::min(chunkFrames, rawScratchMaxFrames);
    int32_t gotTotal = 0;
    for (int attempt = 0; attempt < 2 && gotTotal < target; ++attempt) {
      const int32_t r = readNonBlocking(
          rawScratchBytes + static_cast<size_t>(gotTotal) * bytesPerFrame,
          target - gotTotal);
      if (r < 0) {
        if (outErrorCode) *outErrorCode = r;
        std::fill_n(outL, chunkFrames, 0.0f);
        std::fill_n(outR, chunkFrames, 0.0f);
        return PullOutcome::Error;
      }
      if (r == 0) break;
      gotTotal += r;
    }

    if (gotTotal > 0) {
      deinterleaveInputToStereoFloat(fmt, rawScratchBytes, 0, gotTotal, ch,
                                     outL, outR);
    }

    if (gotTotal < chunkFrames) {
      const uint32_t fade = std::min<uint32_t>(static_cast<uint32_t>(gotTotal),
                                               kUnderrunFadeSamples);
      for (uint32_t i = 0; i < fade; ++i) {
        const float g =
            static_cast<float>(fade - 1 - i) / static_cast<float>(fade);
        outL[gotTotal - static_cast<int32_t>(fade) + static_cast<int32_t>(i)] *=
            g;
        outR[gotTotal - static_cast<int32_t>(fade) + static_cast<int32_t>(i)] *=
            g;
      }
      std::fill(outL + gotTotal, outL + chunkFrames, 0.0f);
      std::fill(outR + gotTotal, outR + chunkFrames, 0.0f);
      underruns_.fetch_add(1, std::memory_order_relaxed);
      phase_ = Phase::Cushion;
      cushionCallbacks_ = 0;
      return PullOutcome::Underrun;
    }

    return PullOutcome::Ok;
  }

  /// Convenience single-chunk wrapper (when `numFrames <= rawScratchMaxFrames`).
  template <typename ReadFn, typename AvailFn>
  PullOutcome pull(InputSampleFormat fmt, int32_t inChannels,
                   uint8_t* rawScratchBytes, int32_t rawScratchMaxFrames,
                   float* outL, float* outR, int32_t numFrames,
                   ReadFn&& readNonBlocking, AvailFn&& availableFrames,
                   int32_t* outErrorCode = nullptr) {
    const PullOutcome prep = beginCallback(
        numFrames, fmt, inChannels, rawScratchBytes, rawScratchMaxFrames,
        readNonBlocking, availableFrames, outErrorCode);
    if (prep != PullOutcome::Ok) {
      std::fill_n(outL, numFrames, 0.0f);
      std::fill_n(outR, numFrames, 0.0f);
      return prep;
    }
    return readChunk(fmt, inChannels, rawScratchBytes, rawScratchMaxFrames,
                     outL, outR, numFrames, readNonBlocking, outErrorCode);
  }

 private:
  static int32_t sampleBytesForFormat(InputSampleFormat fmt) {
    switch (fmt) {
      case InputSampleFormat::PcmFloat:
      case InputSampleFormat::PcmI32:
        return 4;
      case InputSampleFormat::PcmI24Packed:
        return 3;
      case InputSampleFormat::PcmI16:
        return 2;
      case InputSampleFormat::Unspecified:
        return 0;
    }
    return 0;
  }

  int32_t inBurst_ = 192;
  int32_t outBurst_ = 192;
  int32_t maxBurst_ = 192;
  int32_t cushionFrames_ = 192;
  int32_t maxBacklogFrames_ = 448;
  Phase phase_ = Phase::Drain;
  int32_t drainCallbacks_ = 0;
  int32_t cushionCallbacks_ = 0;
  bool sawInputData_ = false;
  std::atomic<uint32_t> underruns_{0};
  std::atomic<uint32_t> overruns_{0};
  std::atomic<int32_t> lastBacklogFrames_{0};
};

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_FULL_DUPLEX_PULL_H_

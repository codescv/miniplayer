#ifndef MINIPLAYER_AMP_DSP_STEREO_SPSC_RING_BUFFER_H_
#define MINIPLAYER_AMP_DSP_STEREO_SPSC_RING_BUFFER_H_

#include <algorithm>
#include <atomic>
#include <cstddef>
#include <cstdint>

namespace miniplayer::amp {

/// Lock-free, wait-free single-producer / single-consumer stereo ring buffer
/// bridging the AAudio input callback (producer) and the AAudio output
/// callback (consumer). Fixed power-of-two capacity, zero heap allocations,
/// cache-line separated indices.
///
/// The consumer side additionally implements the live-monitor output policy:
///   * Priming: emits silence until `targetPrimeFrames` are buffered.
///   * Underrun: drains what is available, fades the tail to zero over 16
///     samples, zero-fills the remainder, counts the event and re-primes.
///   * Clock-drift trimming: when more than `maxFillFrames` are buffered,
///     discards the oldest excess down to `targetPrimeFrames` and counts it.
class StereoSpscRingBuffer {
 public:
  static constexpr uint32_t kCapacity = 16384;  // stereo frames (power of 2)
  static constexpr uint32_t kMask = kCapacity - 1;
  static constexpr uint32_t kUnderrunFadeSamples = 16;

  enum class PullResult : int {
    Priming = 0,
    Ok = 1,
    Underrun = 2,
  };

  StereoSpscRingBuffer() = default;
  StereoSpscRingBuffer(const StereoSpscRingBuffer&) = delete;
  StereoSpscRingBuffer& operator=(const StereoSpscRingBuffer&) = delete;

  /// Resets indices, counters and the output policy. Call ONLY while both the
  /// producer and the consumer are stopped.
  void reset(uint32_t targetPrimeFrames, uint32_t maxFillFrames) {
    writePos_.store(0, std::memory_order_relaxed);
    readPos_.store(0, std::memory_order_relaxed);
    targetPrime_ = std::clamp<uint32_t>(targetPrimeFrames, 1u, kCapacity / 2);
    maxFill_ = std::clamp<uint32_t>(maxFillFrames, targetPrime_ + 1,
                                    kCapacity - 1);
    primed_ = false;
    underruns_.store(0, std::memory_order_relaxed);
    overruns_.store(0, std::memory_order_relaxed);
    producerDrops_.store(0, std::memory_order_relaxed);
    std::atomic_thread_fence(std::memory_order_seq_cst);
  }

  uint32_t targetPrimeFrames() const { return targetPrime_; }
  uint32_t maxFillFrames() const { return maxFill_; }

  /// Frames currently readable (safe from either side).
  uint32_t availableToRead() const {
    const uint64_t w = writePos_.load(std::memory_order_acquire);
    const uint64_t r = readPos_.load(std::memory_order_acquire);
    return static_cast<uint32_t>(w - r);
  }

  uint32_t availableToWrite() const { return kCapacity - availableToRead(); }

  /// Producer: pushes up to `n` frames, returns frames written (drops excess
  /// when full and counts the drop).
  uint32_t write(const float* l, const float* r, uint32_t n) {
    const uint64_t w = writePos_.load(std::memory_order_relaxed);
    const uint64_t rd = readPos_.load(std::memory_order_acquire);
    const uint32_t space = kCapacity - static_cast<uint32_t>(w - rd);
    const uint32_t toWrite = std::min(n, space);
    if (toWrite < n) producerDrops_.fetch_add(1, std::memory_order_relaxed);
    const uint32_t start = static_cast<uint32_t>(w) & kMask;
    const uint32_t first = std::min(toWrite, kCapacity - start);
    std::copy_n(l, first, ch0_ + start);
    std::copy_n(r, first, ch1_ + start);
    if (toWrite > first) {
      std::copy_n(l + first, toWrite - first, ch0_);
      std::copy_n(r + first, toWrite - first, ch1_);
    }
    writePos_.store(w + toWrite, std::memory_order_release);
    return toWrite;
  }

  /// Consumer: pops up to `n` frames, returns frames read.
  uint32_t read(float* l, float* r, uint32_t n) {
    const uint64_t rd = readPos_.load(std::memory_order_relaxed);
    const uint64_t w = writePos_.load(std::memory_order_acquire);
    const uint32_t avail = static_cast<uint32_t>(w - rd);
    const uint32_t toRead = std::min(n, avail);
    const uint32_t start = static_cast<uint32_t>(rd) & kMask;
    const uint32_t first = std::min(toRead, kCapacity - start);
    std::copy_n(ch0_ + start, first, l);
    std::copy_n(ch1_ + start, first, r);
    if (toRead > first) {
      std::copy_n(ch0_, toRead - first, l + first);
      std::copy_n(ch1_, toRead - first, r + first);
    }
    readPos_.store(rd + toRead, std::memory_order_release);
    return toRead;
  }

  /// Consumer: discards up to `n` oldest frames, returns frames discarded.
  uint32_t discard(uint32_t n) {
    const uint64_t rd = readPos_.load(std::memory_order_relaxed);
    const uint64_t w = writePos_.load(std::memory_order_acquire);
    const uint32_t toSkip = std::min(n, static_cast<uint32_t>(w - rd));
    readPos_.store(rd + toSkip, std::memory_order_release);
    return toSkip;
  }

  /// Consumer: live-monitor output pull applying priming, drift trimming and
  /// underrun handling. Always fully writes `n` frames into `l` / `r`.
  PullResult pullForOutput(float* l, float* r, uint32_t n) {
    uint32_t avail = availableToRead();
    if (!primed_) {
      if (avail < targetPrime_) {
        std::fill_n(l, n, 0.0f);
        std::fill_n(r, n, 0.0f);
        return PullResult::Priming;
      }
      primed_ = true;
    }
    if (avail > maxFill_) {
      discard(avail - targetPrime_);
      overruns_.fetch_add(1, std::memory_order_relaxed);
      avail = targetPrime_;
    }
    if (avail < n) {
      const uint32_t got = read(l, r, avail);
      const uint32_t fade = std::min(got, kUnderrunFadeSamples);
      for (uint32_t i = 0; i < fade; ++i) {
        const float g = static_cast<float>(fade - 1 - i) /
                        static_cast<float>(fade);
        l[got - fade + i] *= g;
        r[got - fade + i] *= g;
      }
      std::fill(l + got, l + n, 0.0f);
      std::fill(r + got, r + n, 0.0f);
      underruns_.fetch_add(1, std::memory_order_relaxed);
      primed_ = false;  // rebuild the cushion before resuming
      return PullResult::Underrun;
    }
    read(l, r, n);
    return PullResult::Ok;
  }

  uint32_t underrunCount() const {
    return underruns_.load(std::memory_order_relaxed);
  }
  uint32_t overrunCount() const {
    return overruns_.load(std::memory_order_relaxed);
  }
  uint32_t producerDropCount() const {
    return producerDrops_.load(std::memory_order_relaxed);
  }
  bool isPrimed() const { return primed_; }

 private:
  alignas(64) std::atomic<uint64_t> writePos_{0};
  alignas(64) std::atomic<uint64_t> readPos_{0};
  alignas(64) std::atomic<uint32_t> underruns_{0};
  std::atomic<uint32_t> overruns_{0};
  std::atomic<uint32_t> producerDrops_{0};
  // Consumer-owned policy state (configured in reset() while stopped).
  alignas(64) uint32_t targetPrime_ = 256;
  uint32_t maxFill_ = 768;
  bool primed_ = false;
  alignas(64) float ch0_[kCapacity] = {};
  alignas(64) float ch1_[kCapacity] = {};
};

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_STEREO_SPSC_RING_BUFFER_H_

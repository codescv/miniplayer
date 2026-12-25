#include "AmpSignalChain.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <ios>
#include <limits>
#include <memory>
#include <span>  // NOLINT(build/c++20)
#include <string_view>
#include <utility>

namespace miniplayer::amp {
namespace {

constexpr float kPi = 3.14159265358979323846f;
constexpr float kTwoPi = 6.28318530717958647692f;

inline float dbToLinear(float db) { return std::pow(10.0f, db * 0.05f); }

inline float sanitizeSample(float x) { return std::isfinite(x) ? x : 0.0f; }

// Official NAM loudness reference (dB) used to normalize captured amp output.
constexpr float kNamTargetLoudnessDb = -18.0f;

// Computes per-amp NAM loudness normalization (dB) relative to the -18 dB
// reference, clamped to [-18, +12] dB. Baked atomically into each amp
// `SampleRateAdaptedNam` (never applied to pedals or `FallbackTubeAmp`) so
// both sides of a 20 ms hot-swap crossfade carry their own normalization gain.
inline float computeAmpLoudnessNormDb(const NamMetadata& meta) {
  if (!meta.hasLoudness) return 0.0f;
  const float loudness = static_cast<float>(meta.loudness);
  if (!std::isfinite(loudness)) return 0.0f;
  return std::clamp(kNamTargetLoudnessDb - loudness, -18.0f, 12.0f);
}

// Real-time-safe lock-free peak-hold accumulation: raises `target` to `value`
// if larger. The UI thread drains it with `exchange(0)` so every transient
// between meter polls is captured.
inline void atomicMaxFloat(std::atomic<float>& target, float value) {
  float prev = target.load(std::memory_order_relaxed);
  while (prev < value &&
         !target.compare_exchange_weak(prev, value, std::memory_order_relaxed,
                                       std::memory_order_relaxed)) {
  }
}

inline void atomicMaxU64(std::atomic<uint64_t>& target, uint64_t value) {
  uint64_t prev = target.load(std::memory_order_relaxed);
  while (prev < value &&
         !target.compare_exchange_weak(prev, value, std::memory_order_relaxed,
                                       std::memory_order_relaxed)) {
  }
}

inline void atomicMaxI32(std::atomic<int32_t>& target, int32_t value) {
  int32_t prev = target.load(std::memory_order_relaxed);
  while (prev < value &&
         !target.compare_exchange_weak(prev, value, std::memory_order_relaxed,
                                       std::memory_order_relaxed)) {
  }
}

inline void atomicMinI32(std::atomic<int32_t>& target, int32_t value) {
  int32_t prev = target.load(std::memory_order_relaxed);
  while (prev > value &&
         !target.compare_exchange_weak(prev, value, std::memory_order_relaxed,
                                       std::memory_order_relaxed)) {
  }
}

inline uint64_t monotonicNowNs() {
  return static_cast<uint64_t>(
      std::chrono::duration_cast<std::chrono::nanoseconds>(
          std::chrono::steady_clock::now().time_since_epoch())
          .count());
}

// MARK: - Biquad Filter (RBJ Cookbook)

struct Biquad {
  float b0 = 1.0f, b1 = 0.0f, b2 = 0.0f;
  float a1 = 0.0f, a2 = 0.0f;
  float z1 = 0.0f, z2 = 0.0f;

  void reset() { z1 = z2 = 0.0f; }

  void setHighPass(double sr, float freqHz, float q = 0.70710678f) {
    const float fc = std::clamp(freqHz, 10.0f, static_cast<float>(sr * 0.45));
    const float w0 = kTwoPi * fc / static_cast<float>(sr);
    const float cs = std::cos(w0);
    const float sn = std::sin(w0);
    const float alpha = sn / (2.0f * q);
    const float a0 = 1.0f + alpha;
    b0 = ((1.0f + cs) * 0.5f) / a0;
    b1 = -(1.0f + cs) / a0;
    b2 = ((1.0f + cs) * 0.5f) / a0;
    a1 = (-2.0f * cs) / a0;
    a2 = (1.0f - alpha) / a0;
  }

  void setLowPass(double sr, float freqHz, float q = 0.70710678f) {
    const float fc = std::clamp(freqHz, 40.0f, static_cast<float>(sr * 0.45));
    const float w0 = kTwoPi * fc / static_cast<float>(sr);
    const float cs = std::cos(w0);
    const float sn = std::sin(w0);
    const float alpha = sn / (2.0f * q);
    const float a0 = 1.0f + alpha;
    b0 = ((1.0f - cs) * 0.5f) / a0;
    b1 = (1.0f - cs) / a0;
    b2 = ((1.0f - cs) * 0.5f) / a0;
    a1 = (-2.0f * cs) / a0;
    a2 = (1.0f - alpha) / a0;
  }

  void setPeaking(double sr, float freqHz, float q, float gainDb) {
    if (std::fabs(gainDb) < 0.01f) {
      b0 = 1.0f;
      b1 = b2 = a1 = a2 = 0.0f;
      return;
    }
    const float fc = std::clamp(freqHz, 20.0f, static_cast<float>(sr * 0.45));
    const float A = std::pow(10.0f, gainDb / 40.0f);
    const float w0 = kTwoPi * fc / static_cast<float>(sr);
    const float cs = std::cos(w0);
    const float sn = std::sin(w0);
    const float alpha = sn / (2.0f * q);
    const float a0 = 1.0f + alpha / A;
    b0 = (1.0f + alpha * A) / a0;
    b1 = (-2.0f * cs) / a0;
    b2 = (1.0f - alpha * A) / a0;
    a1 = (-2.0f * cs) / a0;
    a2 = (1.0f - alpha / A) / a0;
  }

  void setLowShelf(double sr, float freqHz, float gainDb) {
    if (std::fabs(gainDb) < 0.01f) {
      b0 = 1.0f;
      b1 = b2 = a1 = a2 = 0.0f;
      return;
    }
    const float fc = std::clamp(freqHz, 20.0f, static_cast<float>(sr * 0.45));
    const float A = std::pow(10.0f, gainDb / 40.0f);
    const float w0 = kTwoPi * fc / static_cast<float>(sr);
    const float cs = std::cos(w0);
    const float sn = std::sin(w0);
    const float beta = std::sqrt(A) * 1.41421356f * sn;
    const float a0 = (A + 1.0f) + (A - 1.0f) * cs + beta;
    b0 = (A * ((A + 1.0f) - (A - 1.0f) * cs + beta)) / a0;
    b1 = (2.0f * A * ((A - 1.0f) - (A + 1.0f) * cs)) / a0;
    b2 = (A * ((A + 1.0f) - (A - 1.0f) * cs - beta)) / a0;
    a1 = (-2.0f * ((A - 1.0f) + (A + 1.0f) * cs)) / a0;
    a2 = ((A + 1.0f) + (A - 1.0f) * cs - beta) / a0;
  }

  void setHighShelf(double sr, float freqHz, float gainDb) {
    if (std::fabs(gainDb) < 0.01f) {
      b0 = 1.0f;
      b1 = b2 = a1 = a2 = 0.0f;
      return;
    }
    const float fc = std::clamp(freqHz, 20.0f, static_cast<float>(sr * 0.45));
    const float A = std::pow(10.0f, gainDb / 40.0f);
    const float w0 = kTwoPi * fc / static_cast<float>(sr);
    const float cs = std::cos(w0);
    const float sn = std::sin(w0);
    const float beta = std::sqrt(A) * 1.41421356f * sn;
    const float a0 = (A + 1.0f) - (A - 1.0f) * cs + beta;
    b0 = (A * ((A + 1.0f) + (A - 1.0f) * cs + beta)) / a0;
    b1 = (-2.0f * A * ((A - 1.0f) + (A + 1.0f) * cs)) / a0;
    b2 = (A * ((A + 1.0f) + (A - 1.0f) * cs - beta)) / a0;
    a1 = (2.0f * ((A - 1.0f) - (A + 1.0f) * cs)) / a0;
    a2 = ((A + 1.0f) - (A - 1.0f) * cs - beta) / a0;
  }

  inline float process(float x) {
    const float y = b0 * x + z1;
    z1 = b1 * x - a1 * y + z2;
    z2 = b2 * x - a2 * y;
    return y;
  }
};

// MARK: - Portable Precomputed-Twiddle 512-pt Real FFT (zero vDSP dependency)
//
// N = 512 real FFT computed as a 256-point complex FFT of the packed sequence
// z[m] = x[2m] + j*x[2m+1] followed by the standard even/odd split unpack.
// All bit-reversal and twiddle tables are computed once off the audio thread;
// the RT path performs zero std::cos/std::sin calls and zero allocations.

struct RealFft512Tables {
  static constexpr int kHalf = 256;
  std::array<uint16_t, kHalf> bitRev{};
  std::array<float, kHalf / 2> twRe{};  // cos(2*pi*k/256)
  std::array<float, kHalf / 2> twIm{};  // -sin(2*pi*k/256)  (forward kernel)
  std::array<float, kHalf> wRe{};       // cos(2*pi*k/512)
  std::array<float, kHalf> wIm{};       // -sin(2*pi*k/512)  (forward W_512^k)

  RealFft512Tables() {
    for (int i = 0; i < kHalf; ++i) {
      int r = 0;
      for (int b = 0; b < 8; ++b) {
        if (i & (1 << b)) r |= 1 << (7 - b);
      }
      bitRev[i] = static_cast<uint16_t>(r);
    }
    constexpr double kTwoPiD = 6.283185307179586476925286766559;
    for (int k = 0; k < kHalf / 2; ++k) {
      const double a = kTwoPiD * static_cast<double>(k) / 256.0;
      twRe[k] = static_cast<float>(std::cos(a));
      twIm[k] = static_cast<float>(-std::sin(a));
    }
    for (int k = 0; k < kHalf; ++k) {
      const double a = kTwoPiD * static_cast<double>(k) / 512.0;
      wRe[k] = static_cast<float>(std::cos(a));
      wIm[k] = static_cast<float>(-std::sin(a));
    }
  }
};

const RealFft512Tables& realFftTables() {
  static const RealFft512Tables kTables;
  return kTables;
}

/// In-place unscaled 256-point complex radix-2 FFT (forward: e^{-j}, inverse:
/// e^{+j}, no 1/N scaling).
void complexFft256(const RealFft512Tables& t, float* __restrict re,
                   float* __restrict im, bool inverse) {
  constexpr int kN = RealFft512Tables::kHalf;
  for (int i = 0; i < kN; ++i) {
    const int j = t.bitRev[i];
    if (i < j) {
      std::swap(re[i], re[j]);
      std::swap(im[i], im[j]);
    }
  }
  const float sign = inverse ? -1.0f : 1.0f;
  for (int len = 2; len <= kN; len <<= 1) {
    const int half = len >> 1;
    const int step = kN / len;
    for (int i = 0; i < kN; i += len) {
      for (int j = 0; j < half; ++j) {
        const float wr = t.twRe[j * step];
        const float wi = sign * t.twIm[j * step];
        const int a = i + j;
        const int b = a + half;
        const float vr = re[b] * wr - im[b] * wi;
        const float vi = re[b] * wi + im[b] * wr;
        re[b] = re[a] - vr;
        im[b] = im[a] - vi;
        re[a] += vr;
        im[a] += vi;
      }
    }
  }
}

/// Exact unscaled forward 512-pt real DFT. Output packed split layout:
/// outRe[0] = X[0] (DC), outIm[0] = X[256] (Nyquist), outRe/outIm[k] = X[k].
void realFftForward512(const RealFft512Tables& t, const float* __restrict in,
                       float* __restrict outRe, float* __restrict outIm,
                       float* __restrict zRe, float* __restrict zIm) {
  constexpr int kH = RealFft512Tables::kHalf;
  for (int m = 0; m < kH; ++m) {
    zRe[m] = in[2 * m];
    zIm[m] = in[2 * m + 1];
  }
  complexFft256(t, zRe, zIm, false);
  outRe[0] = zRe[0] + zIm[0];
  outIm[0] = zRe[0] - zIm[0];
  for (int k = 1; k < kH; ++k) {
    const int nk = kH - k;
    const float zr = zRe[k];
    const float zi = zIm[k];
    const float cr = zRe[nk];   // conj(Z[256-k]).re
    const float ci = -zIm[nk];  // conj(Z[256-k]).im
    const float er = 0.5f * (zr + cr);
    const float ei = 0.5f * (zi + ci);
    const float dr = 0.5f * (zr - cr);
    const float di = 0.5f * (zi - ci);
    // O = -j * D
    const float orr = di;
    const float oi = -dr;
    const float wr = t.wRe[k];
    const float wi = t.wIm[k];
    outRe[k] = er + (wr * orr - wi * oi);
    outIm[k] = ei + (wr * oi + wi * orr);
  }
}

/// Unscaled inverse of `realFftForward512`: writes 512 * x[n] into `out`.
void realFftInverse512(const RealFft512Tables& t, const float* __restrict inRe,
                       const float* __restrict inIm, float* __restrict out,
                       float* __restrict zRe, float* __restrict zIm) {
  constexpr int kH = RealFft512Tables::kHalf;
  {
    const float x0 = inRe[0];
    const float xN = inIm[0];
    zRe[0] = x0 + xN;  // E'[0]
    zIm[0] = x0 - xN;  // O'[0]
  }
  for (int k = 1; k < kH; ++k) {
    const int nk = kH - k;
    const float xr = inRe[k];
    const float xi = inIm[k];
    const float yr = inRe[nk];   // conj(X[256-k]).re
    const float yi = -inIm[nk];  // conj(X[256-k]).im
    const float er = xr + yr;
    const float ei = xi + yi;
    const float dr = xr - yr;
    const float di = xi - yi;
    // O' = D * conj(W^k)
    const float wr = t.wRe[k];
    const float wi = t.wIm[k];
    const float orr = dr * wr + di * wi;
    const float oi = di * wr - dr * wi;
    // Z' = E' + j * O'
    zRe[k] = er - oi;
    zIm[k] = ei + orr;
  }
  complexFft256(t, zRe, zIm, true);
  for (int m = 0; m < kH; ++m) {
    out[2 * m] = zRe[m];
    out[2 * m + 1] = zIm[m];
  }
}

// MARK: - Built-in Karplus-Strong DI Audition Synthesizer

class BuiltInDiSynth {
 public:
  void prepare(double sr) {
    sr_ = sr > 1000.0 ? sr : 48000.0;
    for (auto& v : voices_) v.delayLine.assign(2048, 0.0f);
    reset();
  }

  void reset() {
    sampleCounter_ = 0;
    stepIdx_ = -1;
    rng_ = 0x12345678u;
    for (auto& v : voices_) {
      std::fill(v.delayLine.begin(), v.delayLine.end(), 0.0f);
      v.active = false;
      v.pos = 0;
      v.lpState = 0.0f;
    }
  }

  void render(AuditionSource src, std::span<float> out) {
    const int frames = static_cast<int>(out.size());
    // 16th-note grid timing tailored to musical style.
    const double bpm = (src == AuditionSource::BuiltInJRock)   ? 185.0
                       : (src == AuditionSource::BuiltInBlues) ? 74.0
                                                               : 108.0;
    const int stepSamples =
        std::max(1, static_cast<int>(sr_ * 60.0 / (bpm * 2.0)));  // 8th notes

    for (int i = 0; i < frames; ++i) {
      const int curStep = static_cast<int>((sampleCounter_ / stepSamples) % 16);
      if (curStep != stepIdx_) {
        stepIdx_ = curStep;
        triggerStep(src, curStep);
      }
      float sum = 0.0f;
      for (auto& v : voices_) {
        if (!v.active) continue;
        const float s = v.delayLine[v.pos];
        const int nextPos = (v.pos + 1) % v.period;
        const float nextS = v.delayLine[nextPos];
        // Karplus-Strong string damping + brightness control
        const float avg = 0.5f * (s + nextS);
        v.lpState = v.brightness * avg + (1.0f - v.brightness) * v.lpState;
        v.delayLine[v.pos] = v.lpState * v.decay;
        v.pos = nextPos;
        sum += s * v.gain;
      }
      out[i] = sum * 0.22f;
      ++sampleCounter_;
    }
  }

 private:
  struct StringVoice {
    std::vector<float> delayLine;
    int period = 200;
    int pos = 0;
    float decay = 0.996f;
    float brightness = 0.65f;
    float lpState = 0.0f;
    float gain = 1.0f;
    bool active = false;
  };

  float nextNoise() {
    rng_ = rng_ * 1664525u + 1013904223u;
    return static_cast<float>(static_cast<int32_t>(rng_)) / 2147483648.0f;
  }

  void pluck(int voiceIdx, float freqHz, float velocity, float decay,
             float bright) {
    auto& v = voices_[voiceIdx % 6];
    const int period = std::clamp(static_cast<int>(sr_ / freqHz), 24, 1900);
    v.period = period;
    v.pos = 0;
    v.decay = decay;
    v.brightness = bright;
    v.gain = velocity;
    v.lpState = 0.0f;
    v.active = true;
    // Plucked string burst with subtle pick transient shape (resembles passive
    // guitar pickup DI)
    float prev = 0.0f;
    for (int i = 0; i < period; ++i) {
      const float env =
          std::sin(kPi * static_cast<float>(i) / static_cast<float>(period));
      const float raw = nextNoise() * env;
      prev = 0.45f * raw + 0.55f * prev;
      v.delayLine[i] = prev;
    }
  }

  void triggerStep(AuditionSource src, int step) {
    if (src == AuditionSource::BuiltInJRock) {
      // Driving J-Rock (Bocchi / MyGO style) E5 -> C5 -> D5 -> B5 eighth-note
      // riff
      static constexpr float kRoots[4] = {164.81f, 130.81f, 146.83f, 123.47f};
      const float root = kRoots[step / 4];
      const bool accent = (step % 4 == 0) || (step % 4 == 2);
      const float vel = accent ? 0.95f : 0.62f;
      const float dec =
          accent ? 0.994f : 0.985f;  // palm mute feel on off-beats
      pluck(0, root, vel, dec, 0.72f);
      pluck(1, root * 1.4983f, vel * 0.85f, dec, 0.68f);             // 5th
      if (accent) pluck(2, root * 2.0f, vel * 0.7f, 0.995f, 0.74f);  // octave
    } else if (src == AuditionSource::BuiltInBlues) {
      // John Mayer Slow-Dancing style C#m / A / E warm blues pentatonic + chord
      // swells
      switch (step) {
        case 0:
          pluck(0, 138.59f, 0.80f, 0.997f, 0.50f);
          pluck(1, 207.65f, 0.70f, 0.997f, 0.48f);
          pluck(2, 329.63f, 0.75f, 0.997f, 0.52f);
          break;
        case 3:
          pluck(3, 415.30f, 0.78f, 0.996f, 0.54f);
          break;
        case 4:
          pluck(4, 369.99f, 0.72f, 0.996f, 0.52f);
          break;
        case 6:
          pluck(5, 329.63f, 0.82f, 0.997f, 0.50f);
          break;
        case 8:
          pluck(0, 110.00f, 0.82f, 0.997f, 0.48f);
          pluck(1, 220.00f, 0.72f, 0.997f, 0.48f);
          pluck(2, 277.18f, 0.70f, 0.997f, 0.50f);
          break;
        case 11:
          pluck(3, 329.63f, 0.76f, 0.996f, 0.55f);
          break;
        case 12:
          pluck(4, 277.18f, 0.72f, 0.996f, 0.50f);
          break;
        case 14:
          pluck(0, 164.81f, 0.85f, 0.997f, 0.52f);
          pluck(1, 246.94f, 0.70f, 0.997f, 0.50f);
          pluck(2, 329.63f, 0.72f, 0.997f, 0.52f);
          break;
        default:
          break;
      }
    } else {
      // Sparkling Clean Arpeggio (Add9 chords)
      static constexpr float kArp[16] = {164.81f, 246.94f, 329.63f, 369.99f,
                                         493.88f, 369.99f, 329.63f, 246.94f,
                                         130.81f, 196.00f, 293.66f, 329.63f,
                                         392.00f, 329.63f, 293.66f, 196.00f};
      pluck(step % 6, kArp[step], 0.72f, 0.9975f, 0.62f);
    }
  }

  double sr_ = 48000.0;
  uint64_t sampleCounter_ = 0;
  int stepIdx_ = -1;
  uint32_t rng_ = 0x12345678u;
  std::array<StringVoice, 6> voices_;
};

// MARK: - Stereo Plate/Room Reverb (Schroeder/Freeverb tuned for guitar)

class GuitarReverb {
 public:
  void prepare(double sr) {
    const double scale = sr / 44100.0;
    static constexpr int kCombBase[4] = {1116, 1188, 1277, 1356};
    static constexpr int kApBase[2] = {556, 441};
    for (int ch = 0; ch < 2; ++ch) {
      const int spread = ch == 0 ? 0 : 23;
      for (int i = 0; i < 4; ++i) {
        int len = std::max(
            32, static_cast<int>(std::lround((kCombBase[i] + spread) * scale)));
        combs_[ch][i].buf.assign(len, 0.0f);
        combs_[ch][i].pos = 0;
        combs_[ch][i].lp = 0.0f;
      }
      for (int i = 0; i < 2; ++i) {
        int len = std::max(
            16, static_cast<int>(std::lround((kApBase[i] + spread) * scale)));
        aps_[ch][i].buf.assign(len, 0.0f);
        aps_[ch][i].pos = 0;
      }
    }
  }

  void reset() {
    for (int ch = 0; ch < 2; ++ch) {
      for (auto& c : combs_[ch]) {
        std::fill(c.buf.begin(), c.buf.end(), 0.0f);
        c.pos = 0;
        c.lp = 0.0f;
      }
      for (auto& a : aps_[ch]) {
        std::fill(a.buf.begin(), a.buf.end(), 0.0f);
        a.pos = 0;
      }
    }
  }

  void processStereo(std::span<float> left, std::span<float> right, float decay,
                     float damp, float mix) {
    if (mix <= 0.001f) return;
    const int frames = static_cast<int>(left.size());
    const float fb = std::clamp(0.55f + decay * 0.38f, 0.5f, 0.94f);
    const float d1 = std::clamp(damp, 0.05f, 0.92f);
    const float d2 = 1.0f - d1;
    const float dry = 1.0f - mix * 0.35f;
    const float wetScale = mix * 0.38f;

    for (int n = 0; n < frames; ++n) {
      const float monoIn = 0.5f * (left[n] + right[n]);
      float outCh[2] = {0.0f, 0.0f};
      for (int ch = 0; ch < 2; ++ch) {
        float acc = 0.0f;
        for (auto& c : combs_[ch]) {
          const float y = c.buf[c.pos];
          c.lp = y * d2 + c.lp * d1;
          c.buf[c.pos] = monoIn + c.lp * fb;
          if (++c.pos >= static_cast<int>(c.buf.size())) c.pos = 0;
          acc += y;
        }
        float v = acc;
        for (auto& a : aps_[ch]) {
          const float bufOut = a.buf[a.pos];
          a.buf[a.pos] = v + bufOut * 0.5f;
          v = bufOut - v * 0.5f;
          if (++a.pos >= static_cast<int>(a.buf.size())) a.pos = 0;
        }
        outCh[ch] = v;
      }
      left[n] = left[n] * dry + outCh[0] * wetScale;
      right[n] = right[n] * dry + outCh[1] * wetScale;
    }
  }

 private:
  struct Comb {
    std::vector<float> buf;
    int pos = 0;
    float lp = 0.0f;
  };
  struct Allpass {
    std::vector<float> buf;
    int pos = 0;
  };
  std::array<std::array<Comb, 4>, 2> combs_;
  std::array<std::array<Allpass, 2>, 2> aps_;
};

// MARK: - Stereo Ping-Pong Delay

class StereoDelay {
 public:
  void prepare(double sr) {
    sr_ = sr > 1000.0 ? sr : 48000.0;
    maxDelaySamples_ = static_cast<int>(std::ceil(sr_ * 1.25)) + 64;
    bufL_.assign(maxDelaySamples_, 0.0f);
    bufR_.assign(maxDelaySamples_, 0.0f);
    reset();
  }

  void reset() {
    std::fill(bufL_.begin(), bufL_.end(), 0.0f);
    std::fill(bufR_.begin(), bufR_.end(), 0.0f);
    writePos_ = 0;
    lpL_ = lpR_ = 0.0f;
  }

  void processStereo(std::span<float> left, std::span<float> right,
                     float timeMs, float feedback, float toneHz, float mix,
                     bool pingPong) {
    if (mix <= 0.001f) return;
    const int frames = static_cast<int>(left.size());
    const int delaySamples =
        std::clamp(static_cast<int>(std::lround(timeMs * 0.001 * sr_)), 16,
                   maxDelaySamples_ - 4);
    const float fb = std::clamp(feedback, 0.0f, 0.85f);
    const float alpha =
        1.0f - std::exp(-kTwoPi * std::clamp(toneHz, 500.0f, 12000.0f) /
                        static_cast<float>(sr_));

    for (int n = 0; n < frames; ++n) {
      int readPos = writePos_ - delaySamples;
      if (readPos < 0) readPos += maxDelaySamples_;
      const float dL = bufL_[readPos];
      const float dR = bufR_[readPos];
      lpL_ += alpha * (dL - lpL_);
      lpR_ += alpha * (dR - lpR_);

      const float inL = left[n];
      const float inR = right[n];
      if (pingPong) {
        // First repeat enters left, bounces right, then left...
        const float monoIn = 0.5f * (inL + inR);
        bufL_[writePos_] = monoIn + lpR_ * fb;
        bufR_[writePos_] = lpL_ * fb;
      } else {
        bufL_[writePos_] = inL + lpL_ * fb;
        bufR_[writePos_] = inR + lpR_ * fb;
      }
      if (++writePos_ >= maxDelaySamples_) writePos_ = 0;

      left[n] = inL + lpL_ * mix;
      right[n] = inR + lpR_ * mix;
    }
  }

 private:
  double sr_ = 48000.0;
  int maxDelaySamples_ = 64000;
  int writePos_ = 0;
  float lpL_ = 0.0f;
  float lpR_ = 0.0f;
  std::vector<float> bufL_;
  std::vector<float> bufR_;
};

// MARK: - Built-in Fallback Analytical Tube Amp (used only if no NAM model is
// loaded)

class FallbackTubeAmp {
 public:
  void prepare(double sr) {
    preHpf_.setHighPass(sr, 95.0f, 0.707f);
    postLpf_.setLowPass(sr, 5200.0f, 0.707f);
    reset();
  }
  void reset() {
    preHpf_.reset();
    postLpf_.reset();
  }
  void process(std::span<const float> in, std::span<float> out) {
    const int n = static_cast<int>(in.size());
    for (int i = 0; i < n; ++i) {
      float x = preHpf_.process(in[i]) * 2.4f;
      // Asymmetric warm triode saturation
      float y = std::tanh(x + 0.12f * x * x) - 0.04f;
      out[i] = postLpf_.process(y * 0.45f);
    }
  }

 private:
  Biquad preHpf_;
  Biquad postLpf_;
};

// MARK: - WAV Reader (PCM 16/24/32 + IEEE Float 32 + Extensible)

bool decodeWavBytes(std::span<const uint8_t> data, std::vector<float>& monoOut,
                    double& sampleRateOut, std::string* err) {
  const size_t size = data.size();
  auto rd16 = [&](size_t off) -> uint16_t {
    return static_cast<uint16_t>(data[off] | (data[off + 1] << 8));
  };
  auto rd32 = [&](size_t off) -> uint32_t {
    return static_cast<uint32_t>(data[off]) |
           (static_cast<uint32_t>(data[off + 1]) << 8) |
           (static_cast<uint32_t>(data[off + 2]) << 16) |
           (static_cast<uint32_t>(data[off + 3]) << 24);
  };
  auto matchTag = [&](size_t off, std::string_view tag) -> bool {
    if (off + tag.size() > size) return false;
    for (size_t k = 0; k < tag.size(); ++k) {
      if (data[off + k] != static_cast<uint8_t>(tag[k])) return false;
    }
    return true;
  };

  if (size < 44 || !matchTag(0, "RIFF") || !matchTag(8, "WAVE")) {
    if (err) *err = "Not a valid RIFF WAVE file";
    return false;
  }

  uint16_t audioFormat = 0;
  uint16_t channels = 0;
  uint32_t sampleRate = 0;
  uint16_t bitsPerSample = 0;
  std::span<const uint8_t> pcmSpan;
  bool hasPcm = false;

  size_t pos = 12;
  while (pos + 8 <= size) {
    const uint32_t chunkSize = rd32(pos + 4);
    const size_t body = pos + 8;
    if (body + chunkSize > size) break;

    if (matchTag(pos, "fmt ") && chunkSize >= 16) {
      audioFormat = rd16(body);
      channels = rd16(body + 2);
      sampleRate = rd32(body + 4);
      bitsPerSample = rd16(body + 14);
      if (audioFormat == 0xFFFE && chunkSize >= 40) {
        // WAVE_FORMAT_EXTENSIBLE: subformat GUID first 2 bytes hold actual
        // format tag (1 or 3).
        audioFormat = rd16(body + 24);
      }
    } else if (matchTag(pos, "data")) {
      pcmSpan = data.subspan(body, chunkSize);
      hasPcm = true;
    }
    pos = body + chunkSize + (chunkSize & 1u);
  }

  if (!hasPcm || channels == 0 || sampleRate < 8000 ||
      (audioFormat != 1 && audioFormat != 3)) {
    if (err) *err = "Unsupported WAV format (requires PCM or IEEE Float)";
    return false;
  }

  const size_t bytesPerSample = bitsPerSample / 8;
  const bool validFormat =
      (audioFormat == 3 && bitsPerSample == 32) ||
      (audioFormat == 1 &&
       (bitsPerSample == 16 || bitsPerSample == 24 || bitsPerSample == 32));
  if (!validFormat || bytesPerSample == 0) {
    if (err)
      *err =
          "Unsupported WAV bit depth (requires 16/24/32 PCM or 32-bit float)";
    return false;
  }
  const size_t frameStride = bytesPerSample * channels;
  const size_t numFrames = pcmSpan.size() / frameStride;
  monoOut.resize(numFrames);
  const float invCh = 1.0f / static_cast<float>(channels);

  for (size_t f = 0; f < numFrames; ++f) {
    float acc = 0.0f;
    for (uint16_t c = 0; c < channels; ++c) {
      const std::span<const uint8_t> p =
          pcmSpan.subspan(f * frameStride + c * bytesPerSample, bytesPerSample);
      float s = 0.0f;
      if (audioFormat == 3 && bitsPerSample == 32) {
        const uint32_t bits = static_cast<uint32_t>(p[0]) |
                              (static_cast<uint32_t>(p[1]) << 8) |
                              (static_cast<uint32_t>(p[2]) << 16) |
                              (static_cast<uint32_t>(p[3]) << 24);
        s = std::bit_cast<float>(bits);
      } else if (audioFormat == 1 && bitsPerSample == 16) {
        int16_t v = static_cast<int16_t>(p[0] | (p[1] << 8));
        s = static_cast<float>(v) / 32768.0f;
      } else if (audioFormat == 1 && bitsPerSample == 24) {
        int32_t v = static_cast<int32_t>(p[0]) |
                    (static_cast<int32_t>(p[1]) << 8) |
                    (static_cast<int32_t>(p[2]) << 16);
        if (v & 0x800000) v |= ~0xFFFFFF;
        s = static_cast<float>(v) / 8388608.0f;
      } else if (audioFormat == 1 && bitsPerSample == 32) {
        int32_t v = static_cast<int32_t>(p[0]) |
                    (static_cast<int32_t>(p[1]) << 8) |
                    (static_cast<int32_t>(p[2]) << 16) |
                    (static_cast<int32_t>(p[3]) << 24);
        s = static_cast<float>(v) / 2147483648.0f;
      }
      acc += sanitizeSample(s);
    }
    monoOut[f] = acc * invCh;
  }

  sampleRateOut = static_cast<double>(sampleRate);
  return true;
}

}  // namespace

namespace detail {
void realFft512Forward(const float* in512, float* outRe256, float* outIm256) {
  std::array<float, RealFft512Tables::kHalf> zRe{};
  std::array<float, RealFft512Tables::kHalf> zIm{};
  realFftForward512(realFftTables(), in512, outRe256, outIm256, zRe.data(),
                    zIm.data());
}

void realFft512Inverse(const float* inRe256, const float* inIm256,
                       float* out512) {
  std::array<float, RealFft512Tables::kHalf> zRe{};
  std::array<float, RealFft512Tables::kHalf> zIm{};
  realFftInverse512(realFftTables(), inRe256, inIm256, out512, zRe.data(),
                    zIm.data());
}
}  // namespace detail

// MARK: - IrCabinetConvolver Implementation

struct IrCabinetConvolver::Impl {
  static constexpr int kHalfN = kFftSize / 2;

  std::array<float, kHeadSize> headIr{};
  int headLen = 0;
  std::array<float, kHeadSize> headHist{};
  int headHistPos = 0;

  int numTailParts = 0;
  // Each partition stores kHalfN complex bins in split real/imag layout.
  // Packed real-FFT layout: re[0] = DC, im[0] = Nyquist (vDSP-compatible).
  std::vector<std::array<float, kHalfN>> irRe;
  std::vector<std::array<float, kHalfN>> irIm;
  std::vector<std::array<float, kHalfN>> fdlRe;
  std::vector<std::array<float, kHalfN>> fdlIm;
  int fdlPos = 0;

  // Overlap-save input accumulator (last kBlockSize + current kBlockSize).
  std::array<float, kFftSize> timeIn{};
  int accumPos = 0;
  std::array<float, kBlockSize> tailOutBuf{};

  std::array<float, kHalfN> accRe{};
  std::array<float, kHalfN> accIm{};
  std::array<float, kFftSize> tempTime{};

  // Portable real-FFT tables (constructed on the loader thread) + scratch.
  const RealFft512Tables* fft = &realFftTables();
  std::array<float, kHalfN> zRe{};
  std::array<float, kHalfN> zIm{};

  void reset() {
    headHist.fill(0.0f);
    headHistPos = 0;
    timeIn.fill(0.0f);
    tailOutBuf.fill(0.0f);
    accumPos = 0;
    fdlPos = 0;
    for (auto& p : fdlRe) p.fill(0.0f);
    for (auto& p : fdlIm) p.fill(0.0f);
  }

  void computeTailBlock() {
    if (numTailParts <= 0) {
      tailOutBuf.fill(0.0f);
      return;
    }
    realFftForward512(*fft, timeIn.data(), fdlRe[fdlPos].data(),
                      fdlIm[fdlPos].data(), zRe.data(), zIm.data());

    accRe.fill(0.0f);
    accIm.fill(0.0f);
    float* __restrict ar = accRe.data();
    float* __restrict ai = accIm.data();
    for (int p = 0; p < numTailParts; ++p) {
      int idx = fdlPos - p;
      if (idx < 0) idx += numTailParts;
      const float* __restrict xr = fdlRe[idx].data();
      const float* __restrict xi = fdlIm[idx].data();
      const float* __restrict hr = irRe[p].data();
      const float* __restrict hi = irIm[p].data();
      // Packed DC (re[0]) and Nyquist (im[0]) are purely real.
      const float dc = ar[0] + xr[0] * hr[0];
      const float ny = ai[0] + xi[0] * hi[0];
      for (int k = 0; k < kHalfN; ++k) {
        ar[k] += xr[k] * hr[k] - xi[k] * hi[k];
        ai[k] += xr[k] * hi[k] + xi[k] * hr[k];
      }
      ar[0] = dc;
      ai[0] = ny;
    }

    realFftInverse512(*fft, accRe.data(), accIm.data(), tempTime.data(),
                      zRe.data(), zIm.data());
    // IR spectra are pre-scaled by 1 / kFftSize, so tempTime is exact.
    std::copy_n(std::span<const float>(tempTime).subspan(kBlockSize).begin(),
                kBlockSize, tailOutBuf.begin());
    if (++fdlPos >= numTailParts) fdlPos = 0;
  }
};

IrCabinetConvolver::IrCabinetConvolver() : impl_(std::make_unique<Impl>()) {}
IrCabinetConvolver::~IrCabinetConvolver() = default;

int IrCabinetConvolver::tailPartitionCount() const {
  return impl_ ? impl_->numTailParts : 0;
}

bool IrCabinetConvolver::loadImpulse(const std::vector<float>& irSamples) {
  if (irSamples.empty()) return false;
  const int maxSamples = kHeadSize + kMaxPartitions * kBlockSize;
  totalLength_ = std::min<int>(static_cast<int>(irSamples.size()), maxSamples);

  impl_->headIr.fill(0.0f);
  impl_->headLen = std::min(totalLength_, kHeadSize);
  for (int i = 0; i < impl_->headLen; ++i)
    impl_->headIr[i] = sanitizeSample(irSamples[i]);

  const int tailSamples = std::max(0, totalLength_ - kHeadSize);
  impl_->numTailParts = (tailSamples + kBlockSize - 1) / kBlockSize;
  impl_->irRe.assign(impl_->numTailParts, {});
  impl_->irIm.assign(impl_->numTailParts, {});
  impl_->fdlRe.assign(impl_->numTailParts, {});
  impl_->fdlIm.assign(impl_->numTailParts, {});

  for (int p = 0; p < impl_->numTailParts; ++p) {
    std::array<float, kFftSize> padded{};
    const int base = kHeadSize + p * kBlockSize;
    const int count = std::min(kBlockSize, totalLength_ - base);
    for (int i = 0; i < count; ++i)
      padded[i] = sanitizeSample(irSamples[base + i]);
    realFftForward512(*impl_->fft, padded.data(), impl_->irRe[p].data(),
                      impl_->irIm[p].data(), impl_->zRe.data(),
                      impl_->zIm.data());
    // fwd(x) and fwd(h) are exact unscaled DFTs and the inverse returns
    // kFftSize * IDFT, so bake 1 / kFftSize (= 1 / (2 * kHalfN)) into h.
    const float scale = 1.0f / static_cast<float>(kFftSize);
    for (int k = 0; k < Impl::kHalfN; ++k) {
      impl_->irRe[p][k] *= scale;
      impl_->irIm[p][k] *= scale;
    }
  }

  impl_->reset();
  return true;
}

bool IrCabinetConvolver::loadWavBytes(const uint8_t* data, size_t size,
                                      double hostSampleRate,
                                      std::string* errorOut) {
  std::vector<float> mono;
  double wavSr = 48000.0;
  const std::span<const uint8_t> dataSpan =
      data ? std::span<const uint8_t>(data, size) : std::span<const uint8_t>{};
  if (!decodeWavBytes(dataSpan, mono, wavSr, errorOut)) return false;

  // Pre-trim overly long IRs BEFORE resampling to bound CPU/memory cleanly.
  const size_t preMaxSamples = static_cast<size_t>(wavSr * 0.30);
  if (mono.size() > preMaxSamples) mono.resize(preMaxSamples);

  // Resample if needed (e.g. 44.1 kHz Bogren IR -> 48 kHz host)
  if (std::fabs(wavSr - hostSampleRate) > 1.0 && !mono.empty()) {
    const double ratio = hostSampleRate / wavSr;
    const int newLen =
        std::max(1, static_cast<int>(std::lround(mono.size() * ratio)));
    std::vector<float> resampled(newLen, 0.0f);
    for (int i = 0; i < newLen; ++i) {
      const double srcPos = static_cast<double>(i) / ratio;
      const int idx = static_cast<int>(std::floor(srcPos));
      const float frac = static_cast<float>(srcPos - idx);
      const float s0 =
          mono[std::clamp(idx, 0, static_cast<int>(mono.size()) - 1)];
      const float s1 =
          mono[std::clamp(idx + 1, 0, static_cast<int>(mono.size()) - 1)];
      resampled[i] = s0 + (s1 - s0) * frac;
    }
    // Scale energy for sample rate change
    const float gainAdj = static_cast<float>(wavSr / hostSampleRate);
    for (auto& v : resampled) v *= gainAdj;
    mono = std::move(resampled);
  }

  // Trim overly long IRs (> 250 ms) with smooth 10 ms fade-out.
  const int maxLen = std::min(kHeadSize + kMaxPartitions * kBlockSize,
                              static_cast<int>(hostSampleRate * 0.25));
  if (static_cast<int>(mono.size()) > maxLen) {
    mono.resize(maxLen);
    const int fadeN = std::min(480, maxLen / 4);
    for (int i = 0; i < fadeN; ++i) {
      const float c = std::cos(0.5f * kPi * static_cast<float>(i) /
                               static_cast<float>(fadeN));
      mono[maxLen - fadeN + i] *= c * c;
    }
  }

  // L2 energy normalization: many commercial cabinet IR packs ship
  // peak-normalized to ~0.99 (L2 ~ +6 dB, guitar passband +10..+14 dB hot),
  // while natural studio captures sit near L2 ~ -9 dB. Normalize every WAV IR
  // to a common -10 dB L2 energy (Parseval: unity-ish guitar passband gain)
  // so switching cabinets never jumps 15+ dB in loudness. Raw sample loads via
  // `loadImpulse()` stay untouched (bit-exact convolver math).
  constexpr float kTargetIrL2 = 0.31622777f;  // -10.0 dB
  double sumSq = 0.0;
  for (const float v : mono) sumSq += static_cast<double>(v) * v;
  const float l2 = static_cast<float>(std::sqrt(sumSq));
  if (l2 > 1e-6f) {
    const float norm = std::clamp(kTargetIrL2 / l2, 0.01f, 32.0f);
    for (auto& v : mono) v *= norm;
  }
  return loadImpulse(mono);
}

bool IrCabinetConvolver::loadWavFile(const std::string& filePath,
                                     double hostSampleRate,
                                     std::string* errorOut) {
  static constexpr std::streamoff kMaxWavFileBytes = 64 * 1024 * 1024;
  std::ifstream ifs(filePath, std::ios::binary | std::ios::ate);
  if (!ifs) {
    if (errorOut) *errorOut = "Unable to open IR WAV file: " + filePath;
    return false;
  }
  const std::streamoff fileSize = ifs.tellg();
  if (fileSize <= 0 || fileSize > kMaxWavFileBytes) {
    if (errorOut) *errorOut = "IR WAV file empty or exceeds 64 MB limit";
    return false;
  }
  ifs.seekg(0, std::ios::beg);
  std::vector<uint8_t> bytes(static_cast<size_t>(fileSize));
  if (!ifs.read(reinterpret_cast<char*>(bytes.data()), fileSize)) {
    if (errorOut) *errorOut = "Failed reading IR WAV file";
    return false;
  }
  return loadWavBytes(bytes.data(), bytes.size(), hostSampleRate, errorOut);
}

void IrCabinetConvolver::reset() { impl_->reset(); }

void IrCabinetConvolver::process(const float* input, float* output,
                                 int numFrames) {
  if (numFrames <= 0 || !input || !output) return;
  const std::span<const float> inSpan(input, static_cast<size_t>(numFrames));
  const std::span<float> outSpan(output, static_cast<size_t>(numFrames));
  if (totalLength_ <= 0) {
    if (input != output) {
      std::copy(inSpan.begin(), inSpan.end(), outSpan.begin());
    }
    return;
  }

  // Exact hybrid 0-latency convolution:
  //   y[n] = sum_{k=0..headLen-1} h[k] * x[n-k]  +  tailOutBuf[accumPos]
  // Where tailOutBuf holds the overlap-save convolution of x[n - kBlockSize ..]
  // with h[kHeadSize ..].
  for (int i = 0; i < numFrames; ++i) {
    const float x = inSpan[i];

    // 1. Direct head FIR (0-sample latency)
    impl_->headHist[impl_->headHistPos] = x;
    float yHead = 0.0f;
    int hp = impl_->headHistPos;
    const int hLen = impl_->headLen;
    const auto& hIr = impl_->headIr;
    const auto& hBuf = impl_->headHist;
    // Split into two contiguous loops to avoid modulo inside inner loop.
    const int firstSpan = std::min(hLen, hp + 1);
    for (int k = 0; k < firstSpan; ++k) yHead += hIr[k] * hBuf[hp - k];
    for (int k = firstSpan; k < hLen; ++k)
      yHead += hIr[k] * hBuf[kHeadSize + hp - k];
    if (++impl_->headHistPos >= kHeadSize) impl_->headHistPos = 0;

    // 2. Read ready tail sample (already computed at the start of this
    // 256-sample frame!)
    const float yTail =
        (impl_->numTailParts > 0) ? impl_->tailOutBuf[impl_->accumPos] : 0.0f;
    outSpan[i] = yHead + yTail;

    // 3. Feed overlap-save input accumulator; when a 256-sample block
    // completes, compute next tail block.
    if (impl_->numTailParts > 0) {
      impl_->timeIn[kBlockSize + impl_->accumPos] = x;
      if (++impl_->accumPos >= kBlockSize) {
        impl_->computeTailBlock();
        // Slide second half to first half for overlap-save.
        std::copy_n(
            std::span<const float>(impl_->timeIn).subspan(kBlockSize).begin(),
            kBlockSize, impl_->timeIn.begin());
        impl_->accumPos = 0;
      }
    }
  }
}

// MARK: - Lock-Free Hot-Swap Slot (20 ms equal-power crossfade, zero
// audio-thread deletes)

template <typename ProcessorT>
class HotSwapSlot {
 public:
  static constexpr uint32_t kRetireRingSize = 32;  // power of 2

  void prepare(double sr) {
    xfadeTotal_.store(std::max(64, static_cast<int>(sr * 0.020)),
                      std::memory_order_relaxed);
  }

  /// Called from background thread to schedule a replacement (or nullptr to
  /// clear).
  void stage(std::shared_ptr<ProcessorT> next) {
    std::lock_guard<std::mutex> lock(stageMutex_);
    staged_ = std::move(next);
    hasStaged_.store(true, std::memory_order_release);
  }

  /// Called from background/UI thread to release retired instances strictly off
  /// the audio thread.
  void collectGarbage() {
    uint32_t tail = retireTail_.load(std::memory_order_relaxed);
    const uint32_t head = retireHead_.load(std::memory_order_acquire);
    while (tail != head) {
      std::shared_ptr<ProcessorT> dead =
          std::move(retireRing_[tail & (kRetireRingSize - 1)]);
      retireRing_[tail & (kRetireRingSize - 1)].reset();
      ++tail;
      retireTail_.store(tail, std::memory_order_release);
      // `dead` destructs here on background thread.
    }
  }

  void resetAudioThread() {
    if (active_) active_->reset();
    if (fadingOut_) fadingOut_->reset();
    xfadeRemaining_ = 0;
  }

  /// Checks for a newly staged object on the audio thread (non-blocking
  /// try_lock).
  void pollStaged() {
    if (!hasStaged_.load(std::memory_order_acquire)) return;
    if (!stageMutex_.try_lock()) return;
    std::shared_ptr<ProcessorT> incoming = std::move(staged_);
    hasStaged_.store(false, std::memory_order_relaxed);
    stageMutex_.unlock();

    if (fadingOut_) retire(std::move(fadingOut_));
    fadingOut_ = std::move(active_);
    active_ = std::move(incoming);
    xfadeRemaining_ = xfadeTotal_.load(std::memory_order_relaxed);
  }

  bool hasActive() const { return active_ != nullptr || fadingOut_ != nullptr; }
  bool isCrossfading() const { return xfadeRemaining_ > 0; }
  ProcessorT* activeRaw() const { return active_.get(); }

  template <typename FallbackFn>
  void process(std::span<const float> in, std::span<float> out,
               std::span<float> temp, FallbackFn&& fallback,
               bool fadeFromFallback = true) {
    const int n = static_cast<int>(in.size());
    pollStaged();
    if (xfadeRemaining_ <= 0) {
      if (active_) {
        active_->process(in.data(), out.data(), n);
      } else {
        fallback(in, out);
      }
      return;
    }

    // Crossfade between fadingOut_ and active_
    if (fadingOut_) {
      fadingOut_->process(in.data(), temp.data(), n);
    } else if (fadeFromFallback) {
      fallback(in, temp);
    } else {
      std::fill(temp.begin(), temp.end(), 0.0f);
    }

    if (active_)
      active_->process(in.data(), out.data(), n);
    else
      fallback(in, out);

    const int total = std::max(1, xfadeTotal_.load(std::memory_order_relaxed));
    for (int i = 0; i < n; ++i) {
      if (xfadeRemaining_ > 0) {
        const float progress = 1.0f - static_cast<float>(xfadeRemaining_) /
                                          static_cast<float>(total);
        const float wNew = 0.5f - 0.5f * std::cos(kPi * progress);
        out[i] = temp[i] * (1.0f - wNew) + out[i] * wNew;
        --xfadeRemaining_;
      }
    }
    if (xfadeRemaining_ <= 0 && fadingOut_) {
      retire(std::move(fadingOut_));
    }
  }

 private:
  /// Lock-free, zero-allocation SPSC push onto retire ring (audio thread
  /// producer).
  void retire(std::shared_ptr<ProcessorT> oldObj) {
    if (!oldObj) return;
    const uint32_t head = retireHead_.load(std::memory_order_relaxed);
    const uint32_t tail = retireTail_.load(std::memory_order_acquire);
    if (head - tail < kRetireRingSize) {
      retireRing_[head & (kRetireRingSize - 1)] = std::move(oldObj);
      retireHead_.store(head + 1, std::memory_order_release);
    }
    // If ring were ever full (32 uncollected swaps in a row), oldObj falls out
    // of scope safely.
  }

  std::mutex stageMutex_;
  std::shared_ptr<ProcessorT> staged_;
  std::atomic<bool> hasStaged_{false};

  std::shared_ptr<ProcessorT> active_;
  std::shared_ptr<ProcessorT> fadingOut_;
  std::atomic<int> xfadeTotal_{960};
  int xfadeRemaining_ = 0;

  std::array<std::shared_ptr<ProcessorT>, kRetireRingSize> retireRing_;
  std::atomic<uint32_t> retireHead_{0};
  std::atomic<uint32_t> retireTail_{0};
};

// MARK: - Real Studio DI Audition Clip (looping mono buffer)

struct AuditionClipPlayer {
  std::vector<float> samples;
  int pos = 0;

  void reset() { pos = 0; }

  void process(const float* /*unused*/, float* out, int numFrames) {
    if (!out || numFrames <= 0) return;
    const std::span<float> outSpan(out, static_cast<size_t>(numFrames));
    const int len = static_cast<int>(samples.size());
    if (len <= 0) {
      std::fill(outSpan.begin(), outSpan.end(), 0.0f);
      return;
    }
    int p = (pos >= 0 && pos < len) ? pos : 0;
    for (int i = 0; i < numFrames; ++i) {
      outSpan[i] = samples[p];
      if (++p >= len) p = 0;
    }
    pos = p;
  }
};

inline int auditionClipSlotIndex(AuditionSource src) {
  switch (src) {
    case AuditionSource::BuiltInJRock:
      return 0;
    case AuditionSource::BuiltInLead:
      return 1;
    case AuditionSource::BuiltInBlues:
      return 2;
    case AuditionSource::BuiltInClean:
      return 3;
    default:
      return -1;
  }
}

// MARK: - AmpSignalChain::Impl

struct AmpSignalChain::Impl {
  static constexpr int kTunerRingSize = 8192;  // power of 2
  static constexpr int kMaxDiSeconds = 15;

  double sr = 48000.0;
  int maxBlock = 1024;
  std::atomic<double> atomicSr{48000.0};
  std::atomic<int> atomicMaxBlock{1024};

  // Seqlock for wait-free parameter transfer UI -> audio thread (with ARM64
  // fences + writer lock).
  std::mutex paramWriteMutex;
  std::atomic<uint32_t> paramSeq{0};
  AmpChainParams sharedParams;
  AmpChainParams audioParams;

  // Hot-swappable DSP slots
  HotSwapSlot<SampleRateAdaptedNam> pedalNamSlot;
  HotSwapSlot<SampleRateAdaptedNam> ampNamSlot;
  HotSwapSlot<IrCabinetConvolver> cabIrSlot;
  std::array<HotSwapSlot<AuditionClipPlayer>, 4> auditionClipSlots;

  FallbackTubeAmp fallbackAmp;
  BuiltInDiSynth diSynth;
  AuditionSource lastAuditionSource = AuditionSource::LiveInput;
  std::atomic<bool> pendingClearSpaceTails{false};
  int spaceMuteFadeSamples = 0;
  int spaceMuteFadeTotal = 240;
  float smoothedSectionTrim = 1.0f;
  float smoothedPanL = 1.0f;
  float smoothedPanR = 1.0f;

  // User DI loop recorder (preallocated 15s @ 48kHz = 720,000 floats)
  std::vector<float> diRecordBuf;
  std::atomic<int> diRecordedLength{0};
  int diPlayPos = 0;
  bool wasRecordingDI = false;

  // Noise Gate state
  float gateEnv = 0.0f;
  float gateGain = 1.0f;
  int gateHoldCounter = 0;

  // Built-in Drive DSP (TS808 / BD-2 / RAT 2x oversampled) & Pedal NAM Tilt EQ
  Biquad drivePreHpf;
  Biquad bd2PreHpf;
  Biquad bd2Presence;
  Biquad ratPreHpf;
  Biquad driveToneLpf;
  Biquad pedalTiltLow;
  Biquad pedalTiltHigh;
  float driveLastIn = 0.0f;
  float ratSlewState = 0.0f;
  float driveDcPrevX = 0.0f;
  float driveDcPrevY = 0.0f;
  DriveMode lastDriveMode = DriveMode::BuiltInTS808;
  float lastDriveTone = -1.0f;
  float lastPedalTiltTone = -1.0f;

  // Cab HPF & LPF (4-stage cascade for steep 48 dB/oct)
  Biquad cabHpf;
  std::array<Biquad, 4> cabLpf;
  float lastCabHpfHz = -1.0f;
  float lastCabLpfHz = -1.0f;
  bool lastCabSteep = false;

  // 4-Band EQ
  Biquad eqBass, eqMid, eqTreble, eqPresence;
  float lastBass = 999.f, lastMid = 999.f, lastTreble = 999.f, lastPres = 999.f;

  // Post Compressor
  float compEnv = 0.0f;

  // Space
  StereoDelay delay;
  GuitarReverb reverb;

  // Scratch buffers (preallocated for maxBlock)
  std::vector<float> monoBuf;
  std::vector<float> scratchBuf;
  std::vector<float> tempSwapBuf;
  std::vector<float> pedalDryBuf;

  // Tuner lock-free ring buffer
  std::array<float, kTunerRingSize> tunerRing{};
  std::atomic<uint32_t> tunerWritePos{0};

  // Atomic meters
  std::atomic<float> rawInPeak{0.0f};
  std::atomic<float> rawInRms{0.0f};
  std::atomic<float> inPeak{0.0f};
  std::atomic<float> inRms{0.0f};
  std::atomic<bool> inClip{false};
  std::atomic<float> outPeak{0.0f};
  std::atomic<float> outRms{0.0f};
  std::atomic<bool> limiterHit{false};
  std::atomic<bool> recordingNow{false};

  // Lock-free real-time render telemetry (windowed + lifetime)
  std::atomic<uint64_t> perfCallbackCount{0};
  std::atomic<int32_t> perfMinFrames{std::numeric_limits<int32_t>::max()};
  std::atomic<int32_t> perfMaxFrames{0};
  std::atomic<int32_t> perfLastFrames{0};
  std::atomic<uint64_t> perfRenderTotalNs{0};
  std::atomic<uint64_t> perfRenderMaxNs{0};
  std::atomic<uint64_t> perfPullTotalNs{0};
  std::atomic<uint64_t> perfPullMaxNs{0};
  std::atomic<uint64_t> perfProcessMaxNs{0};
  std::atomic<uint64_t> perfPedalNamMaxNs{0};
  std::atomic<uint64_t> perfAmpNamMaxNs{0};
  std::atomic<uint64_t> perfCabIrMaxNs{0};
  std::atomic<uint64_t> perfMaxGapNs{0};
  std::atomic<uint32_t> perfOverrunCount{0};
  std::atomic<uint32_t> perfNearOverrunCount{0};
  std::atomic<uint32_t> perfLateGapCount{0};
  std::atomic<uint32_t> perfPullErrorCount{0};
  std::atomic<int32_t> perfLastPullStatus{0};
  std::atomic<uint32_t> perfXfadeCallbacks{0};

  std::atomic<bool> perfAmpLoaded{false};
  std::atomic<bool> perfPedalLoaded{false};
  std::atomic<bool> perfCabLoaded{false};
  std::atomic<bool> perfAmpResampling{false};
  std::atomic<bool> perfPedalResampling{false};
  std::atomic<int32_t> perfIrTailPartitions{0};

  std::atomic<uint64_t> perfLifeCallbacks{0};
  std::atomic<uint64_t> perfLifeOverruns{0};
  std::atomic<uint64_t> perfLifeLateGaps{0};
  std::atomic<uint64_t> perfLifePullErrors{0};
  std::atomic<uint64_t> perfLifeMaxRenderNs{0};
  std::atomic<uint64_t> perfLifeMaxGapNs{0};

  void prepare(double sampleRate, int maxBlk) {
    const double prevSr = sr;
    sr = sampleRate > 1000.0 ? sampleRate : 48000.0;
    maxBlock = std::max(64, maxBlk);
    atomicSr.store(sr, std::memory_order_release);
    atomicMaxBlock.store(maxBlock, std::memory_order_release);
    monoBuf.assign(maxBlock, 0.0f);
    scratchBuf.assign(maxBlock, 0.0f);
    tempSwapBuf.assign(maxBlock, 0.0f);
    pedalDryBuf.assign(maxBlock, 0.0f);

    const size_t targetDiCap = static_cast<size_t>(sr * kMaxDiSeconds);
    const int existingLen = diRecordedLength.load(std::memory_order_acquire);
    if (diRecordBuf.empty()) {
      diRecordBuf.assign(targetDiCap, 0.0f);
      diRecordedLength.store(0, std::memory_order_release);
    } else if (std::fabs(prevSr - sr) > 1.0 && existingLen > 0) {
      // Preserve user's recorded DI loop across sample-rate changes via linear
      // resampling.
      const int newLen = std::min(
          static_cast<int>(targetDiCap),
          std::max(
              1, static_cast<int>(std::llround(existingLen * (sr / prevSr)))));
      std::vector<float> resampled(targetDiCap, 0.0f);
      const double step =
          static_cast<double>(existingLen) / static_cast<double>(newLen);
      for (int i = 0; i < newLen; ++i) {
        const double pos = i * step;
        const int idx = std::min(existingLen - 1, static_cast<int>(pos));
        const int idxNext = std::min(existingLen - 1, idx + 1);
        const float frac = static_cast<float>(pos - idx);
        resampled[i] =
            diRecordBuf[idx] + (diRecordBuf[idxNext] - diRecordBuf[idx]) * frac;
      }
      diRecordBuf = std::move(resampled);
      diRecordedLength.store(newLen, std::memory_order_release);
    } else if (diRecordBuf.size() != targetDiCap) {
      diRecordBuf.resize(targetDiCap, 0.0f);
      if (existingLen > static_cast<int>(targetDiCap)) {
        diRecordedLength.store(static_cast<int>(targetDiCap),
                               std::memory_order_release);
      }
    }
    diPlayPos = 0;

    pedalNamSlot.prepare(sr);
    ampNamSlot.prepare(sr);
    cabIrSlot.prepare(sr);
    for (auto& slot : auditionClipSlots) slot.prepare(sr);
    fallbackAmp.prepare(sr);
    diSynth.prepare(sr);
    delay.prepare(sr);
    reverb.prepare(sr);
    spaceMuteFadeTotal = std::max(64, static_cast<int>(sr * 0.006));
    spaceMuteFadeSamples = 0;
    smoothedSectionTrim = 1.0f;
    smoothedPanL = 1.0f;
    smoothedPanR = 1.0f;
    drivePreHpf.setHighPass(sr, 720.0f, 0.707f);
    bd2PreHpf.setHighPass(sr, 120.0f, 0.707f);
    bd2Presence.setPeaking(sr, 1800.0f, 0.75f, 2.0f);
    ratPreHpf.setHighPass(sr, 220.0f, 0.707f);
    driveToneLpf.setLowPass(sr, 3600.0f, 0.707f);
    pedalTiltLow.setLowShelf(sr, 300.0f, 0.0f);
    pedalTiltHigh.setHighShelf(sr, 1800.0f, 0.0f);
    lastDriveTone = -1.0f;
    lastPedalTiltTone = -1.0f;
    lastCabHpfHz = -1.0f;
    lastCabLpfHz = -1.0f;
    lastBass = lastMid = lastTreble = lastPres = 999.0f;
    reset();
  }

  void reset() {
    pedalNamSlot.resetAudioThread();
    ampNamSlot.resetAudioThread();
    cabIrSlot.resetAudioThread();
    for (auto& slot : auditionClipSlots) slot.resetAudioThread();
    fallbackAmp.reset();
    diSynth.reset();
    drivePreHpf.reset();
    bd2PreHpf.reset();
    bd2Presence.reset();
    ratPreHpf.reset();
    driveToneLpf.reset();
    pedalTiltLow.reset();
    pedalTiltHigh.reset();
    driveLastIn = 0.0f;
    ratSlewState = 0.0f;
    driveDcPrevX = 0.0f;
    driveDcPrevY = 0.0f;
    cabHpf.reset();
    for (auto& f : cabLpf) f.reset();
    eqBass.reset();
    eqMid.reset();
    eqTreble.reset();
    eqPresence.reset();
    compEnv = 0.0f;
    gateEnv = 0.0f;
    gateGain = 1.0f;
    gateHoldCounter = 0;
    delay.reset();
    reverb.reset();
    diPlayPos = 0;
  }

  void readAudioParamsWaitFree() {
    const uint32_t s1 = paramSeq.load(std::memory_order_acquire);
    if (s1 & 1u)
      return;  // Writer currently updating; keep last valid snapshot for 1.3
               // ms.
    AmpChainParams candidate = sharedParams;
    std::atomic_thread_fence(std::memory_order_acquire);
    const uint32_t s2 = paramSeq.load(std::memory_order_relaxed);
    if (s1 == s2) audioParams = candidate;
  }

  void updateFilterCoefficientsIfNeeded(const AmpChainParams& p) {
    if (p.driveMode != lastDriveMode) {
      drivePreHpf.reset();
      bd2PreHpf.reset();
      bd2Presence.reset();
      ratPreHpf.reset();
      driveToneLpf.reset();
      pedalTiltLow.reset();
      pedalTiltHigh.reset();
      driveLastIn = 0.0f;
      ratSlewState = 0.0f;
      driveDcPrevX = 0.0f;
      driveDcPrevY = 0.0f;
      lastDriveMode = p.driveMode;
      lastDriveTone = -1.0f;
      lastPedalTiltTone = -1.0f;
    }
    const float clampedDriveTone = std::clamp(p.driveTone, 0.0f, 1.0f);
    if (std::fabs(clampedDriveTone - lastDriveTone) > 0.002f) {
      if (p.driveMode == DriveMode::BuiltInBD2) {
        driveToneLpf.setLowPass(sr, 1600.0f + clampedDriveTone * 7900.0f,
                                0.707f);
      } else if (p.driveMode == DriveMode::BuiltInRAT) {
        driveToneLpf.setLowPass(sr, 1200.0f + clampedDriveTone * 9300.0f,
                                0.707f);
      } else {
        driveToneLpf.setLowPass(sr, 1400.0f + clampedDriveTone * 5800.0f,
                                0.707f);
      }
      lastDriveTone = clampedDriveTone;
    }
    const float clampedPedalTone = std::clamp(p.pedalNamTone, 0.0f, 1.0f);
    if (std::fabs(clampedPedalTone - lastPedalTiltTone) > 0.002f) {
      const float tilt = clampedPedalTone - 0.5f;  // -0.5 .. +0.5
      if (std::fabs(tilt) < 0.01f) {
        pedalTiltLow.setLowShelf(sr, 300.0f, 0.0f);
        pedalTiltHigh.setHighShelf(sr, 1800.0f, 0.0f);
        pedalTiltLow.reset();
        pedalTiltHigh.reset();
      } else {
        pedalTiltLow.setLowShelf(sr, 300.0f, -tilt * 5.0f);
        pedalTiltHigh.setHighShelf(sr, 1800.0f, tilt * 13.0f);
      }
      lastPedalTiltTone = clampedPedalTone;
    }
    if (std::fabs(p.cabHpfHz - lastCabHpfHz) > 0.5f) {
      cabHpf.setHighPass(sr, p.cabHpfHz, 0.7071f);
      lastCabHpfHz = p.cabHpfHz;
    }
    if (std::fabs(p.cabLpfHz - lastCabLpfHz) > 5.0f ||
        p.cabSteepLpf != lastCabSteep) {
      // Butterworth Q values: 2nd-order = 0.7071; 8th-order (48 dB/oct) = 4
      // cascaded 2nd-order stages
      static constexpr float kButter8Q[4] = {0.5098f, 0.6013f, 0.8999f,
                                             2.5629f};
      if (p.cabSteepLpf) {
        for (int i = 0; i < 4; ++i)
          cabLpf[i].setLowPass(sr, p.cabLpfHz, kButter8Q[i]);
      } else {
        cabLpf[0].setLowPass(sr, p.cabLpfHz, 0.7071f);
      }
      lastCabLpfHz = p.cabLpfHz;
      lastCabSteep = p.cabSteepLpf;
    }
    if (std::fabs(p.eqBassDb - lastBass) > 0.05f) {
      eqBass.setLowShelf(sr, 110.0f, p.eqBassDb);
      lastBass = p.eqBassDb;
    }
    if (std::fabs(p.eqMidDb - lastMid) > 0.05f) {
      eqMid.setPeaking(sr, 750.0f, 1.0f, p.eqMidDb);
      lastMid = p.eqMidDb;
    }
    if (std::fabs(p.eqTrebleDb - lastTreble) > 0.05f) {
      eqTreble.setPeaking(sr, 2600.0f, 0.85f, p.eqTrebleDb);
      lastTreble = p.eqTrebleDb;
    }
    if (std::fabs(p.eqPresenceDb - lastPres) > 0.05f) {
      eqPresence.setHighShelf(sr, 4800.0f, p.eqPresenceDb);
      lastPres = p.eqPresenceDb;
    }
  }
};

AmpSignalChain::AmpSignalChain(double sampleRate, int maxBlockSize)
    : impl_(std::make_unique<Impl>()), sampleRate_(sampleRate) {
  impl_->prepare(sampleRate, maxBlockSize);
}

AmpSignalChain::~AmpSignalChain() = default;

void AmpSignalChain::prepare(double sampleRate, int maxBlockSize) {
  sampleRate_ = sampleRate > 1000.0 ? sampleRate : 48000.0;
  impl_->prepare(sampleRate_, maxBlockSize);
}

void AmpSignalChain::reset() { impl_->reset(); }

void AmpSignalChain::updateParams(const AmpChainParams& params) {
  std::lock_guard<std::mutex> lock(impl_->paramWriteMutex);
  const uint32_t seq = impl_->paramSeq.load(std::memory_order_relaxed);
  impl_->paramSeq.store(seq + 1, std::memory_order_relaxed);
  // Prevent writes to sharedParams from reordering before odd sequence number
  // on ARM64.
  std::atomic_thread_fence(std::memory_order_seq_cst);
  impl_->sharedParams = params;
  impl_->paramSeq.store(seq + 2, std::memory_order_release);
}

bool AmpSignalChain::loadAmpNamFile(const std::string& path,
                                    NamMetadata* outMeta, std::string* err,
                                    float stageCompensationDb) {
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  const int curMaxBlk = impl_->atomicMaxBlock.load(std::memory_order_acquire);
  auto model = NamModel::loadFromFile(path, curMaxBlk, err);
  if (!model) return false;
  model->prewarm();
  if (outMeta) *outMeta = model->metadata();
  const float loudnessNormDb = computeAmpLoudnessNormDb(model->metadata());
  auto adapted = std::make_shared<SampleRateAdaptedNam>(
      std::move(model), curSr, curMaxBlk, stageCompensationDb, loudnessNormDb);
  impl_->ampNamSlot.stage(std::move(adapted));
  return true;
}

bool AmpSignalChain::loadAmpNamJson(const std::string& jsonText,
                                    NamMetadata* outMeta, std::string* err,
                                    float stageCompensationDb) {
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  const int curMaxBlk = impl_->atomicMaxBlock.load(std::memory_order_acquire);
  auto model = NamModel::loadFromJson(jsonText, curMaxBlk, err);
  if (!model) return false;
  model->prewarm();
  if (outMeta) *outMeta = model->metadata();
  const float loudnessNormDb = computeAmpLoudnessNormDb(model->metadata());
  auto adapted = std::make_shared<SampleRateAdaptedNam>(
      std::move(model), curSr, curMaxBlk, stageCompensationDb, loudnessNormDb);
  impl_->ampNamSlot.stage(std::move(adapted));
  return true;
}

bool AmpSignalChain::loadAmpNamJsonBytes(const uint8_t* data, size_t size,
                                         NamMetadata* outMeta,
                                         std::string* err,
                                         float stageCompensationDb) {
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  const int curMaxBlk = impl_->atomicMaxBlock.load(std::memory_order_acquire);
  auto model = NamModel::loadFromJsonBytes(data, size, curMaxBlk, err);
  if (!model) return false;
  model->prewarm();
  if (outMeta) *outMeta = model->metadata();
  const float loudnessNormDb = computeAmpLoudnessNormDb(model->metadata());
  auto adapted = std::make_shared<SampleRateAdaptedNam>(
      std::move(model), curSr, curMaxBlk, stageCompensationDb, loudnessNormDb);
  impl_->ampNamSlot.stage(std::move(adapted));
  return true;
}

void AmpSignalChain::clearAmpNam() { impl_->ampNamSlot.stage(nullptr); }

bool AmpSignalChain::loadPedalNamFile(const std::string& path,
                                      NamMetadata* outMeta, std::string* err,
                                      float stageCompensationDb) {
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  const int curMaxBlk = impl_->atomicMaxBlock.load(std::memory_order_acquire);
  auto model = NamModel::loadFromFile(path, curMaxBlk, err);
  if (!model) return false;
  model->prewarm();
  if (outMeta) *outMeta = model->metadata();
  auto adapted = std::make_shared<SampleRateAdaptedNam>(
      std::move(model), curSr, curMaxBlk, stageCompensationDb);
  impl_->pedalNamSlot.stage(std::move(adapted));
  return true;
}

bool AmpSignalChain::loadPedalNamJson(const std::string& jsonText,
                                      NamMetadata* outMeta, std::string* err,
                                      float stageCompensationDb) {
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  const int curMaxBlk = impl_->atomicMaxBlock.load(std::memory_order_acquire);
  auto model = NamModel::loadFromJson(jsonText, curMaxBlk, err);
  if (!model) return false;
  model->prewarm();
  if (outMeta) *outMeta = model->metadata();
  auto adapted = std::make_shared<SampleRateAdaptedNam>(
      std::move(model), curSr, curMaxBlk, stageCompensationDb);
  impl_->pedalNamSlot.stage(std::move(adapted));
  return true;
}

bool AmpSignalChain::loadPedalNamJsonBytes(const uint8_t* data, size_t size,
                                           NamMetadata* outMeta,
                                           std::string* err,
                                           float stageCompensationDb) {
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  const int curMaxBlk = impl_->atomicMaxBlock.load(std::memory_order_acquire);
  auto model = NamModel::loadFromJsonBytes(data, size, curMaxBlk, err);
  if (!model) return false;
  model->prewarm();
  if (outMeta) *outMeta = model->metadata();
  auto adapted = std::make_shared<SampleRateAdaptedNam>(
      std::move(model), curSr, curMaxBlk, stageCompensationDb);
  impl_->pedalNamSlot.stage(std::move(adapted));
  return true;
}

void AmpSignalChain::clearPedalNam() { impl_->pedalNamSlot.stage(nullptr); }

bool AmpSignalChain::loadCabIrFile(const std::string& path, std::string* err) {
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  auto conv = std::make_shared<IrCabinetConvolver>();
  if (!conv->loadWavFile(path, curSr, err)) return false;
  impl_->cabIrSlot.stage(std::move(conv));
  return true;
}

bool AmpSignalChain::loadCabIrWavBytes(const uint8_t* data, size_t size,
                                       std::string* err) {
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  auto conv = std::make_shared<IrCabinetConvolver>();
  if (!conv->loadWavBytes(data, size, curSr, err)) return false;
  impl_->cabIrSlot.stage(std::move(conv));
  return true;
}

bool AmpSignalChain::loadCabIrSamples(const std::vector<float>& samples) {
  auto conv = std::make_shared<IrCabinetConvolver>();
  if (!conv->loadImpulse(samples)) return false;
  impl_->cabIrSlot.stage(std::move(conv));
  return true;
}

void AmpSignalChain::clearCabIr() { impl_->cabIrSlot.stage(nullptr); }

bool AmpSignalChain::loadAuditionSampleFile(AuditionSource source,
                                            const std::string& path,
                                            std::string* err) {
  const int slotIdx = auditionClipSlotIndex(source);
  if (slotIdx < 0 || slotIdx >= 4) {
    if (err) *err = "Unsupported audition sample slot";
    return false;
  }
  static constexpr std::streamoff kMaxDiWavBytes = 64 * 1024 * 1024;
  std::ifstream ifs(path, std::ios::binary | std::ios::ate);
  if (!ifs) {
    if (err) *err = "Unable to open DI WAV file: " + path;
    return false;
  }
  const std::streamoff fileSize = ifs.tellg();
  if (fileSize <= 0 || fileSize > kMaxDiWavBytes) {
    if (err) *err = "DI WAV file empty or exceeds 64 MB limit";
    return false;
  }
  ifs.seekg(0, std::ios::beg);
  std::vector<uint8_t> bytes(static_cast<size_t>(fileSize));
  if (!ifs.read(reinterpret_cast<char*>(bytes.data()), fileSize)) {
    if (err) *err = "Failed reading DI WAV file";
    return false;
  }
  return loadAuditionSampleWavBytes(source, bytes.data(), bytes.size(), err);
}

bool AmpSignalChain::loadAuditionSampleWavBytes(AuditionSource source,
                                                const uint8_t* data,
                                                size_t size,
                                                std::string* err) {
  const int slotIdx = auditionClipSlotIndex(source);
  if (slotIdx < 0 || slotIdx >= 4) {
    if (err) *err = "Unsupported audition sample slot";
    return false;
  }
  if (data == nullptr || size == 0 || size > 64u * 1024u * 1024u) {
    if (err) *err = "DI WAV bytes empty or exceed 64 MB limit";
    return false;
  }
  const std::span<const uint8_t> bytes(data, size);
  std::vector<float> mono;
  double wavSr = 48000.0;
  if (!decodeWavBytes(bytes, mono, wavSr, err)) {
    return false;
  }
  if (mono.empty()) {
    if (err) *err = "Empty DI WAV sample";
    return false;
  }
  // Truncate to 20 s BEFORE resampling so pathological WAVs never overflow.
  const size_t preMaxSamples = static_cast<size_t>(wavSr * 20.0);
  if (mono.size() > preMaxSamples) mono.resize(preMaxSamples);
  const double hostSr = impl_->atomicSr.load(std::memory_order_acquire);
  if (std::fabs(wavSr - hostSr) > 1.0) {
    const double ratio = hostSr / wavSr;
    const int newLen =
        std::max(1, static_cast<int>(std::lround(mono.size() * ratio)));
    std::vector<float> resampled(newLen, 0.0f);
    for (int i = 0; i < newLen; ++i) {
      const double srcPos = static_cast<double>(i) / ratio;
      const int idx = static_cast<int>(std::floor(srcPos));
      const float frac = static_cast<float>(srcPos - idx);
      const float s0 =
          mono[std::clamp(idx, 0, static_cast<int>(mono.size()) - 1)];
      const float s1 =
          mono[std::clamp(idx + 1, 0, static_cast<int>(mono.size()) - 1)];
      resampled[i] = s0 + (s1 - s0) * frac;
    }
    mono = std::move(resampled);
  }
  const size_t maxSamples = static_cast<size_t>(hostSr * 20.0);
  if (mono.size() > maxSamples) mono.resize(maxSamples);
  auto clip = std::make_shared<AuditionClipPlayer>();
  clip->samples = std::move(mono);
  impl_->auditionClipSlots[slotIdx].stage(std::move(clip));
  return true;
}

void AmpSignalChain::clearSpaceTails() {
  impl_->pendingClearSpaceTails.store(true, std::memory_order_release);
}

void AmpSignalChain::collectGarbage() {
  impl_->pedalNamSlot.collectGarbage();
  impl_->ampNamSlot.collectGarbage();
  impl_->cabIrSlot.collectGarbage();
  for (auto& slot : impl_->auditionClipSlots) slot.collectGarbage();
}

void AmpSignalChain::clearRecordedDI() {
  impl_->diRecordedLength.store(0, std::memory_order_release);
}

void AmpSignalChain::processStereo(const float* inL, const float* inR,
                                   float* outL, float* outR, int numFrames) {
  if (numFrames <= 0 || !outL || !outR) return;
  const uint64_t procStartNs = monotonicNowNs();
  uint64_t pedalStageNs = 0;
  uint64_t ampStageNs = 0;
  uint64_t cabStageNs = 0;
  bool anyXfade = false;
  const std::span<const float> inLSpan =
      inL ? std::span<const float>(inL, static_cast<size_t>(numFrames))
          : std::span<const float>{};
  const std::span<const float> inRSpan =
      inR ? std::span<const float>(inR, static_cast<size_t>(numFrames))
          : std::span<const float>{};
  const std::span<float> outLSpan(outL, static_cast<size_t>(numFrames));
  const std::span<float> outRSpan(outR, static_cast<size_t>(numFrames));

  impl_->readAudioParamsWaitFree();
  const AmpChainParams& p = impl_->audioParams;

  int offset = 0;
  while (offset < numFrames) {
    const int n = std::min(numFrames - offset, impl_->maxBlock);
    const std::span<float> mono = std::span<float>(impl_->monoBuf).first(n);
    const std::span<float> scratch =
        std::span<float>(impl_->scratchBuf).first(n);
    const std::span<float> swapTmp =
        std::span<float>(impl_->tempSwapBuf).first(n);
    const std::span<float> dstL = outLSpan.subspan(offset, n);
    const std::span<float> dstR = outRSpan.subspan(offset, n);

    // 1. Extract live dry guitar input (for tuner, DI recording, and live
    // mode).
    float rawLivePeak = 0.0f;
    float rawSumSq = 0.0f;
    for (int i = 0; i < n; ++i) {
      const float sL =
          inLSpan.empty() ? 0.0f : sanitizeSample(inLSpan[offset + i]);
      const float sR =
          inRSpan.empty() ? sL : sanitizeSample(inRSpan[offset + i]);
      float s = sL;
      if (p.inputChannel == InputChannelMode::Channel2)
        s = sR;
      else if (p.inputChannel == InputChannelMode::StereoSum)
        s = 0.5f * (sL + sR);
      scratch[i] = s;
      rawLivePeak = std::max(rawLivePeak, std::fabs(s));
      rawSumSq += s * s;
    }
    atomicMaxFloat(impl_->rawInPeak, rawLivePeak);
    impl_->rawInRms.store(std::sqrt(rawSumSq / static_cast<float>(n)),
                          std::memory_order_relaxed);

    // Feed chromatic tuner ring buffer with pure dry guitar input.
    uint32_t wp = impl_->tunerWritePos.load(std::memory_order_relaxed);
    for (int i = 0; i < n; ++i) {
      impl_->tunerRing[wp & (Impl::kTunerRingSize - 1)] = scratch[i];
      ++wp;
    }
    impl_->tunerWritePos.store(wp, std::memory_order_release);

    // Handle user DI loop recording
    if (p.recordDI) {
      if (!impl_->wasRecordingDI) {
        impl_->diRecordedLength.store(0, std::memory_order_relaxed);
        impl_->diPlayPos = 0;
        impl_->wasRecordingDI = true;
      }
      int curLen = impl_->diRecordedLength.load(std::memory_order_relaxed);
      const int cap = static_cast<int>(impl_->diRecordBuf.size());
      const int toCopy = std::min(n, cap - curLen);
      if (toCopy > 0) {
        std::copy_n(scratch.begin(), toCopy,
                    impl_->diRecordBuf.begin() + curLen);
        impl_->diRecordedLength.store(curLen + toCopy,
                                      std::memory_order_release);
      }
      impl_->recordingNow.store(toCopy > 0, std::memory_order_relaxed);
    } else {
      impl_->wasRecordingDI = false;
      impl_->recordingNow.store(false, std::memory_order_relaxed);
    }

    // If neither live monitor nor audition source is active, output clean
    // silence.
    const bool usingAudition = (p.auditionSource != AuditionSource::LiveInput);
    if ((!p.monitorEnabled && !usingAudition) || p.tunerMute) {
      std::fill(dstL.begin(), dstL.end(), 0.0f);
      std::fill(dstR.begin(), dstR.end(), 0.0f);
      const float idleInPeak = rawLivePeak * dbToLinear(p.inputGainDb);
      atomicMaxFloat(impl_->inPeak, idleInPeak);
      impl_->inRms.store(idleInPeak * 0.5f, std::memory_order_relaxed);
      impl_->outRms.store(0.0f, std::memory_order_relaxed);
      offset += n;
      continue;
    }

    // Select active signal source: Live USB guitar vs Real TONE3000 DI Sample /
    // Recorded DI Audition Loop.
    if (p.auditionSource != impl_->lastAuditionSource) {
      impl_->lastAuditionSource = p.auditionSource;
      const int slotIdx = auditionClipSlotIndex(p.auditionSource);
      if (slotIdx >= 0 && slotIdx < 4) {
        if (auto* clip = impl_->auditionClipSlots[slotIdx].activeRaw()) {
          clip->reset();
        }
      }
      if (p.auditionSource == AuditionSource::RecordedDI) {
        impl_->diPlayPos = 0;
      }
    }
    if (p.auditionSource == AuditionSource::LiveInput) {
      std::copy(scratch.begin(), scratch.end(), mono.begin());
    } else if (p.auditionSource == AuditionSource::RecordedDI) {
      const int recLen =
          impl_->diRecordedLength.load(std::memory_order_acquire);
      if (recLen > 64) {
        for (int i = 0; i < n; ++i) {
          mono[i] = impl_->diRecordBuf[impl_->diPlayPos];
          if (++impl_->diPlayPos >= recLen) impl_->diPlayPos = 0;
        }
      } else {
        std::fill(mono.begin(), mono.end(), 0.0f);
      }
    } else {
      const int slotIdx = auditionClipSlotIndex(p.auditionSource);
      if (slotIdx >= 0 && slotIdx < 4) {
        impl_->auditionClipSlots[slotIdx].process(
            scratch, mono, swapTmp,
            [&](std::span<const float> /*in*/, std::span<float> out) {
              impl_->diSynth.render(p.auditionSource, out);
            },
            /*fadeFromFallback=*/false);
      } else {
        impl_->diSynth.render(p.auditionSource, mono);
      }
    }

    // Input gain + calibration + input meters
    const float inGain = dbToLinear(p.inputGainDb);
    float peakIn = 0.0f;
    float sumSqIn = 0.0f;
    for (int i = 0; i < n; ++i) {
      const float v = mono[i] * inGain;
      mono[i] = v;
      const float av = std::fabs(v);
      if (av > peakIn) peakIn = av;
      sumSqIn += v * v;
    }
    atomicMaxFloat(impl_->inPeak, peakIn);
    impl_->inRms.store(std::sqrt(sumSqIn / static_cast<float>(n)),
                       std::memory_order_relaxed);
    // Flag both hard digital clipping and upstream OS/HAL soft-limiters that
    // clamp peaks right below 0 dBFS (~0.935..0.989, -0.58..-0.09 dBFS),
    // including pre-trim live input clipping that in-app attenuation cannot undo.
    if (peakIn >= 0.95f ||
        (p.auditionSource == AuditionSource::LiveInput && rawLivePeak >= 0.935f)) {
      impl_->inClip.store(true, std::memory_order_relaxed);
    }

    // 2. Noise Gate (with 6 dB hysteresis)
    if (p.gateEnabled) {
      const float openThresh = dbToLinear(p.gateThresholdDb);
      const float closeThresh = dbToLinear(p.gateThresholdDb - 6.0f);
      const float attCoeff =
          std::exp(-1.0f / static_cast<float>(impl_->sr * 0.002));
      const float relCoeff = std::exp(
          -1.0f /
          static_cast<float>(
              impl_->sr * std::clamp(p.gateReleaseMs, 20.0f, 500.0f) * 0.001));
      const int holdSamples = static_cast<int>(impl_->sr * 0.025);

      for (int i = 0; i < n; ++i) {
        const float absX = std::fabs(mono[i]);
        impl_->gateEnv = absX > impl_->gateEnv
                             ? absX + 0.90f * (impl_->gateEnv - absX)
                             : absX + 0.9992f * (impl_->gateEnv - absX);
        float target = impl_->gateGain > 0.5f
                           ? (impl_->gateEnv >= closeThresh ? 1.0f : 0.0f)
                           : (impl_->gateEnv >= openThresh ? 1.0f : 0.0f);
        if (target > 0.5f) {
          impl_->gateHoldCounter = holdSamples;
        } else if (impl_->gateHoldCounter > 0) {
          --impl_->gateHoldCounter;
          target = 1.0f;
        }
        const float coeff = target > impl_->gateGain ? attCoeff : relCoeff;
        impl_->gateGain = target + coeff * (impl_->gateGain - target);
        mono[i] *= impl_->gateGain;
      }
    }

    // Update filter coefficients once per chunk before Drive/Cab/EQ run.
    impl_->updateFilterCoefficientsIfNeeded(p);

    // 3. Drive Block (Multi-Mode: TS808 / BD-2 / RAT / Clean Boost / Pedal NAM)
    if (p.driveEnabled) {
      if (p.driveMode == DriveMode::PedalNam) {
        const float pre = dbToLinear(p.pedalNamInputDb);
        const float post = dbToLinear(p.driveLevelDb);
        const float wetMix = std::clamp(p.pedalNamMix, 0.0f, 1.0f);
        const float dryMix = 1.0f - wetMix;
        const bool applyTilt = std::fabs(p.pedalNamTone - 0.5f) >= 0.01f;
        const std::span<float> pedalDry =
            std::span<float>(impl_->pedalDryBuf).first(n);
        std::copy(mono.begin(), mono.end(), pedalDry.begin());
        for (int i = 0; i < n; ++i) scratch[i] = mono[i] * pre;
        const uint64_t tPedal0 = monotonicNowNs();
        impl_->pedalNamSlot.process(
            scratch, mono, swapTmp,
            [](std::span<const float> src, std::span<float> dst) {
              std::copy(src.begin(), src.end(), dst.begin());
            });
        pedalStageNs += monotonicNowNs() - tPedal0;
        if (impl_->pedalNamSlot.isCrossfading()) anyXfade = true;
        if (auto* pedal = impl_->pedalNamSlot.activeRaw()) {
          impl_->perfPedalLoaded.store(true, std::memory_order_relaxed);
          impl_->perfPedalResampling.store(pedal->needsResampling(),
                                           std::memory_order_relaxed);
        } else {
          impl_->perfPedalLoaded.store(false, std::memory_order_relaxed);
          impl_->perfPedalResampling.store(false, std::memory_order_relaxed);
        }
        for (int i = 0; i < n; ++i) {
          float wet = sanitizeSample(mono[i]);
          if (applyTilt) {
            wet = impl_->pedalTiltLow.process(wet);
            wet = impl_->pedalTiltHigh.process(wet);
          }
          mono[i] = (pedalDry[i] * dryMix + wet * wetMix) * post;
        }
      } else if (p.driveMode == DriveMode::BuiltInTS808) {
        // Classic TS808: 720 Hz HPF + 2x oversampled asymmetric clipping +
        // passive Tone LPF
        const float amt = std::clamp(p.driveAmount, 0.0f, 1.0f);
        const float gain = 1.0f + amt * 14.0f;
        const float level = dbToLinear(p.driveLevelDb);
        auto clipDiode = [](float v) -> float {
          // Smooth asymmetric soft clipping
          return v >= 0.0f ? std::tanh(v * 1.15f) * 0.88f
                           : std::tanh(v * 0.92f) * 0.95f;
        };
        for (int i = 0; i < n; ++i) {
          const float dry = mono[i];
          const float shaped = impl_->drivePreHpf.process(dry);
          const float mid = 0.5f * (impl_->driveLastIn + shaped);
          impl_->driveLastIn = shaped;
          const float y0 = clipDiode(mid * gain);
          const float y1 = clipDiode(shaped * gain);
          const float wet = 0.5f * (y0 + y1);
          // TS808 blends a subtle amount of clean dry through op-amp feedback
          // topology.
          const float mixed =
              impl_->driveToneLpf.process(wet * 0.85f + dry * 0.15f);
          mono[i] = mixed * level;
        }
      } else if (p.driveMode == DriveMode::BuiltInBD2) {
        // Boss BD-2 Blues Driver: full-range 120 Hz pre-HPF, cascaded 2-stage
        // asymmetric JFET-style saturation (zero-preserving), 1.8 kHz presence
        // bloom, and 1.6-9.5 kHz passive Tone LPF.
        const float amt = std::clamp(p.driveAmount, 0.0f, 1.0f);
        const float g1 = 1.2f + amt * 6.5f;
        const float g2 = 1.0f + amt * 4.5f;
        const float level = dbToLinear(p.driveLevelDb);
        auto clipBD2 = [&](float v) -> float {
          const float x1 = v * g1;
          const float s1 = x1 >= 0.0f ? std::tanh(x1 * 1.22f) * 0.86f
                                      : std::tanh(x1 * 0.88f) * 0.96f;
          const float x2 = s1 * g2;
          return x2 >= 0.0f ? std::tanh(x2 * 1.10f) * 0.82f
                            : std::tanh(x2 * 0.92f) * 0.90f;
        };
        for (int i = 0; i < n; ++i) {
          const float dry = mono[i];
          const float shaped = impl_->bd2PreHpf.process(dry);
          const float mid = 0.5f * (impl_->driveLastIn + shaped);
          impl_->driveLastIn = shaped;
          const float y0 = clipBD2(mid);
          const float y1 = clipBD2(shaped);
          const float rawWet = 0.5f * (y0 + y1);
          // Tiny 1-pole DC blocker removes asymmetric clipping DC shift.
          const float dcFree =
              rawWet - impl_->driveDcPrevX + 0.996f * impl_->driveDcPrevY;
          impl_->driveDcPrevX = rawWet;
          impl_->driveDcPrevY = dcFree;
          const float voiced = impl_->bd2Presence.process(dcFree);
          const float toned =
              impl_->driveToneLpf.process(voiced * 0.92f + dry * 0.08f);
          mono[i] = toned * level;
        }
      } else if (p.driveMode == DriveMode::BuiltInRAT) {
        // ProCo RAT 2: tight 220 Hz pre-HPF, hard-knee 1N914 silicon clipping +
        // LM308 op-amp slew limiting (2x oversampled), and 1.2-10.5 kHz Filter.
        const float amt = std::clamp(p.driveAmount, 0.0f, 1.0f);
        const float gain = 2.0f + amt * 28.0f;
        const float maxSlew = 0.28f;
        const float level = dbToLinear(p.driveLevelDb);
        auto clipRAT = [&](float v) -> float {
          const float d = v * gain;
          const float a = std::fabs(d);
          const float mag =
              a <= 0.55f ? a : (0.55f + 0.23f * std::tanh((a - 0.55f) / 0.23f));
          const float clipped = d >= 0.0f ? mag : -mag;
          const float delta =
              std::clamp(clipped - impl_->ratSlewState, -maxSlew, maxSlew);
          impl_->ratSlewState += delta;
          return impl_->ratSlewState;
        };
        for (int i = 0; i < n; ++i) {
          const float shaped = impl_->ratPreHpf.process(mono[i]);
          const float mid = 0.5f * (impl_->driveLastIn + shaped);
          impl_->driveLastIn = shaped;
          const float y0 = clipRAT(mid);
          const float y1 = clipRAT(shaped);
          const float wet = 0.5f * (y0 + y1);
          mono[i] = impl_->driveToneLpf.process(wet) * level;
        }
      } else {
        // BuiltInCleanBoost: transparent JFET clean boost (+0 .. +18 dB)
        const float boost = dbToLinear(p.driveAmount * 18.0f + p.driveLevelDb);
        for (int i = 0; i < n; ++i)
          mono[i] = std::tanh(mono[i] * boost * 0.9f) / 0.9f;
      }
    }

    // 4. NAM Amp Head Block (with input_level_dbu calibration & trim).
    // Per-amp NAM loudness normalization is baked into each
    // `SampleRateAdaptedNam` at load time so hot-swap crossfades never apply
    // the incoming amp's normalization gain to the fading-out amp or fallback.
    if (p.ampEnabled) {
      impl_->ampNamSlot.pollStaged();
      float calDb = 0.0f;
      if (auto* amp = impl_->ampNamSlot.activeRaw()) {
        amp->setSlimRatio(p.ampSlimRatio);
        if (p.calibrateToModel && amp->metadata().hasInputLevelDbu) {
          calDb = p.interfaceDbu -
                  static_cast<float>(amp->metadata().inputLevelDbu);
        }
      }
      const float preAmp = dbToLinear(p.ampInputTrimDb + calDb);
      const float postAmp = dbToLinear(p.ampOutputDb);
      for (int i = 0; i < n; ++i) scratch[i] = mono[i] * preAmp;
      const uint64_t tAmp0 = monotonicNowNs();
      impl_->ampNamSlot.process(
          scratch, mono, swapTmp,
          [&](std::span<const float> src, std::span<float> dst) {
            impl_->fallbackAmp.process(src, dst);
          });
      ampStageNs += monotonicNowNs() - tAmp0;
      if (impl_->ampNamSlot.isCrossfading()) anyXfade = true;
      if (auto* amp = impl_->ampNamSlot.activeRaw()) {
        impl_->perfAmpLoaded.store(true, std::memory_order_relaxed);
        impl_->perfAmpResampling.store(amp->needsResampling(),
                                       std::memory_order_relaxed);
      } else {
        impl_->perfAmpLoaded.store(false, std::memory_order_relaxed);
        impl_->perfAmpResampling.store(false, std::memory_order_relaxed);
      }
      for (int i = 0; i < n; ++i) mono[i] = sanitizeSample(mono[i]) * postAmp;
    }

    // 5. Cabinet IR Convolver + HPF / LPF
    if (p.cabEnabled) {
      std::copy(mono.begin(), mono.end(), scratch.begin());
      const uint64_t tCab0 = monotonicNowNs();
      impl_->cabIrSlot.process(
          scratch, mono, swapTmp,
          [](std::span<const float> src, std::span<float> dst) {
            std::copy(src.begin(), src.end(), dst.begin());
          });
      cabStageNs += monotonicNowNs() - tCab0;
      if (impl_->cabIrSlot.isCrossfading()) anyXfade = true;
      if (auto* cab = impl_->cabIrSlot.activeRaw()) {
        impl_->perfCabLoaded.store(true, std::memory_order_relaxed);
        impl_->perfIrTailPartitions.store(cab->tailPartitionCount(),
                                          std::memory_order_relaxed);
      } else {
        impl_->perfCabLoaded.store(false, std::memory_order_relaxed);
        impl_->perfIrTailPartitions.store(0, std::memory_order_relaxed);
      }
      const float cabGain = dbToLinear(p.cabLevelDb);
      for (int i = 0; i < n; ++i) {
        float y = impl_->cabHpf.process(mono[i]);
        if (p.cabSteepLpf) {
          y = impl_->cabLpf[0].process(y);
          y = impl_->cabLpf[1].process(y);
          y = impl_->cabLpf[2].process(y);
          y = impl_->cabLpf[3].process(y);
        } else {
          y = impl_->cabLpf[0].process(y);
        }
        mono[i] = y * cabGain;
      }
    }

    // 6. Optional Post-Compressor (great for clean sustain & S1 intro)
    if (p.compEnabled && p.compRatio > 1.05f) {
      const float thresh = dbToLinear(p.compThresholdDb);
      const float att = std::exp(-1.0f / static_cast<float>(impl_->sr * 0.006));
      const float rel = std::exp(-1.0f / static_cast<float>(impl_->sr * 0.085));
      const float invRatio = 1.0f / p.compRatio;
      // Gentle auto makeup gain
      const float makeup = dbToLinear(
          std::max(0.0f, -p.compThresholdDb * (1.0f - invRatio) * 0.35f));
      for (int i = 0; i < n; ++i) {
        const float absX = std::fabs(mono[i]);
        const float coeff = absX > impl_->compEnv ? att : rel;
        impl_->compEnv = absX + coeff * (impl_->compEnv - absX);
        float gr = 1.0f;
        if (impl_->compEnv > thresh && impl_->compEnv > 1e-6f) {
          const float overDb = 20.0f * std::log10(impl_->compEnv / thresh);
          const float reducedDb = overDb * (1.0f - invRatio);
          gr = dbToLinear(-reducedDb);
        }
        mono[i] *= gr * makeup;
      }
    }

    // 7. 4-Band EQ Tone Stack
    if (p.eqEnabled) {
      for (int i = 0; i < n; ++i) {
        float y = impl_->eqBass.process(mono[i]);
        y = impl_->eqMid.process(y);
        y = impl_->eqTreble.process(y);
        y = impl_->eqPresence.process(y);
        mono[i] = y;
      }
    }

    // Expand to stereo for Space block
    std::copy(mono.begin(), mono.end(), dstL.begin());
    std::copy(mono.begin(), mono.end(), dstR.begin());

    // 8. Space (Stereo Ping-Pong Delay + Stereo Plate/Room Reverb)
    if (impl_->pendingClearSpaceTails.exchange(false,
                                               std::memory_order_acq_rel)) {
      impl_->spaceMuteFadeSamples = impl_->spaceMuteFadeTotal;
    }
    if (p.spaceEnabled) {
      if (impl_->spaceMuteFadeSamples > 0) {
        // Save dry stereo signal in scratch/swapTmp so wet tails fade out
        // smoothly over 6 ms before buffer reset (zero click/pop!).
        std::copy(dstL.begin(), dstL.end(), scratch.begin());
        std::copy(dstR.begin(), dstR.end(), swapTmp.begin());
        if (p.delayEnabled) {
          impl_->delay.processStereo(dstL, dstR, p.delayTimeMs, p.delayFeedback,
                                     p.delayToneHz, p.delayMix,
                                     p.delayPingPong);
        }
        if (p.reverbEnabled) {
          impl_->reverb.processStereo(dstL, dstR, p.reverbDecay,
                                      p.reverbDamping, p.reverbMix);
        }
        const float invTotal =
            1.0f / static_cast<float>(std::max(1, impl_->spaceMuteFadeTotal));
        for (int i = 0; i < n; ++i) {
          if (impl_->spaceMuteFadeSamples > 0) {
            const float wetEnv =
                static_cast<float>(impl_->spaceMuteFadeSamples) * invTotal;
            dstL[i] = scratch[i] + (dstL[i] - scratch[i]) * wetEnv;
            dstR[i] = swapTmp[i] + (dstR[i] - swapTmp[i]) * wetEnv;
            --impl_->spaceMuteFadeSamples;
            if (impl_->spaceMuteFadeSamples == 0) {
              impl_->delay.reset();
              impl_->reverb.reset();
            }
          } else {
            dstL[i] = scratch[i];
            dstR[i] = swapTmp[i];
          }
        }
      } else {
        if (p.delayEnabled) {
          impl_->delay.processStereo(dstL, dstR, p.delayTimeMs, p.delayFeedback,
                                     p.delayToneHz, p.delayMix,
                                     p.delayPingPong);
        }
        if (p.reverbEnabled) {
          impl_->reverb.processStereo(dstL, dstR, p.reverbDecay,
                                      p.reverbDamping, p.reverbMix);
        }
      }
    } else if (impl_->spaceMuteFadeSamples > 0) {
      impl_->spaceMuteFadeSamples = 0;
      impl_->delay.reset();
      impl_->reverb.reset();
    }

    // 9. Master Guitar Gain + Smoothed Section Level/Pan Trim + Soft Brickwall
    // Limiter + Output Meters
    const float targetTrim =
        dbToLinear(std::clamp(p.sectionLevelOffsetDb, -12.0f, 12.0f));
    const float baseMaster = std::clamp(p.masterGainLinear, 0.0f, 2.0f);
    const float clampedPan = std::clamp(p.sectionPan, -1.0f, 1.0f);
    const float panAngle = (clampedPan + 1.0f) * (0.25f * kPi);
    const float targetPanL = std::cos(panAngle) * 1.41421356f;
    const float targetPanR = std::sin(panAngle) * 1.41421356f;
    const float smoothAlpha =
        1.0f - std::exp(-1.0f / static_cast<float>(impl_->sr * 0.006));
    float peakOut = 0.0f;
    float sumSqOut = 0.0f;
    bool hitLimit = false;
    auto softLimit = [&](float v, float gain) -> float {
      v = sanitizeSample(v) * gain;
      const float av = std::fabs(v);
      if (av > 0.85f) {
        hitLimit = true;
        const float excess = (av - 0.85f) / 0.14f;
        const float limited = 0.85f + 0.14f * std::tanh(excess);
        return v >= 0.0f ? limited : -limited;
      }
      return v;
    };
    for (int i = 0; i < n; ++i) {
      impl_->smoothedSectionTrim +=
          smoothAlpha * (targetTrim - impl_->smoothedSectionTrim);
      impl_->smoothedPanL += smoothAlpha * (targetPanL - impl_->smoothedPanL);
      impl_->smoothedPanR += smoothAlpha * (targetPanR - impl_->smoothedPanR);
      const float gBase = baseMaster * impl_->smoothedSectionTrim;
      const float yL = softLimit(dstL[i], gBase * impl_->smoothedPanL);
      const float yR = softLimit(dstR[i], gBase * impl_->smoothedPanR);
      dstL[i] = yL;
      dstR[i] = yR;
      const float pk = std::max(std::fabs(yL), std::fabs(yR));
      if (pk > peakOut) peakOut = pk;
      sumSqOut += 0.5f * (yL * yL + yR * yR);
    }
    atomicMaxFloat(impl_->outPeak, peakOut);
    impl_->outRms.store(std::sqrt(sumSqOut / static_cast<float>(n)),
                        std::memory_order_relaxed);
    if (hitLimit) impl_->limiterHit.store(true, std::memory_order_relaxed);

    offset += n;
  }

  const uint64_t procNs = monotonicNowNs() - procStartNs;
  atomicMaxU64(impl_->perfProcessMaxNs, procNs);
  if (pedalStageNs > 0) atomicMaxU64(impl_->perfPedalNamMaxNs, pedalStageNs);
  if (ampStageNs > 0) atomicMaxU64(impl_->perfAmpNamMaxNs, ampStageNs);
  if (cabStageNs > 0) atomicMaxU64(impl_->perfCabIrMaxNs, cabStageNs);
  if (anyXfade) {
    impl_->perfXfadeCallbacks.fetch_add(1, std::memory_order_relaxed);
  }
}

void AmpSignalChain::recordRenderCallbackTiming(int32_t frames,
                                                uint64_t renderNs,
                                                uint64_t pullNs,
                                                int32_t pullStatus,
                                                uint64_t gapNs) {
  impl_->perfCallbackCount.fetch_add(1, std::memory_order_relaxed);
  impl_->perfLifeCallbacks.fetch_add(1, std::memory_order_relaxed);
  if (frames > 0) {
    atomicMinI32(impl_->perfMinFrames, frames);
    atomicMaxI32(impl_->perfMaxFrames, frames);
    impl_->perfLastFrames.store(frames, std::memory_order_relaxed);
  }
  impl_->perfRenderTotalNs.fetch_add(renderNs, std::memory_order_relaxed);
  atomicMaxU64(impl_->perfRenderMaxNs, renderNs);
  atomicMaxU64(impl_->perfLifeMaxRenderNs, renderNs);
  impl_->perfPullTotalNs.fetch_add(pullNs, std::memory_order_relaxed);
  atomicMaxU64(impl_->perfPullMaxNs, pullNs);
  if (pullStatus != 0) {
    impl_->perfPullErrorCount.fetch_add(1, std::memory_order_relaxed);
    impl_->perfLifePullErrors.fetch_add(1, std::memory_order_relaxed);
    impl_->perfLastPullStatus.store(pullStatus, std::memory_order_relaxed);
  }

  const double curSr = impl_->atomicSr.load(std::memory_order_relaxed);
  const double safeSr = curSr > 1000.0 ? curSr : 48000.0;
  const uint64_t budgetNs =
      frames > 0
          ? static_cast<uint64_t>((static_cast<double>(frames) / safeSr) * 1e9)
          : 0;
  if (budgetNs > 0) {
    if (renderNs > budgetNs) {
      impl_->perfOverrunCount.fetch_add(1, std::memory_order_relaxed);
      impl_->perfLifeOverruns.fetch_add(1, std::memory_order_relaxed);
    } else if (renderNs * 4 > budgetNs * 3) {
      impl_->perfNearOverrunCount.fetch_add(1, std::memory_order_relaxed);
    }
    if (gapNs > 0) {
      atomicMaxU64(impl_->perfMaxGapNs, gapNs);
      atomicMaxU64(impl_->perfLifeMaxGapNs, gapNs);
      // Flag callbacks arriving noticeably late (> max(1.5 * budget, budget
      // + 1.5 ms)), which directly surfaces CoreAudio xruns or stalls elsewhere
      // on the RT thread.
      constexpr uint64_t kLateGraceNs = 1500000;
      const uint64_t lateThreshNs =
          std::max(budgetNs + (budgetNs >> 1), budgetNs + kLateGraceNs);
      if (gapNs > lateThreshNs) {
        impl_->perfLateGapCount.fetch_add(1, std::memory_order_relaxed);
        impl_->perfLifeLateGaps.fetch_add(1, std::memory_order_relaxed);
      }
    }
  }
}

AmpRenderTelemetrySnapshot AmpSignalChain::drainRenderTelemetry() {
  AmpRenderTelemetrySnapshot snap;
  snap.callbackCount =
      impl_->perfCallbackCount.exchange(0, std::memory_order_relaxed);
  const int32_t minF = impl_->perfMinFrames.exchange(
      std::numeric_limits<int32_t>::max(), std::memory_order_relaxed);
  snap.minFrames = (minF == std::numeric_limits<int32_t>::max()) ? 0 : minF;
  snap.maxFrames = impl_->perfMaxFrames.exchange(0, std::memory_order_relaxed);
  snap.lastFrames = impl_->perfLastFrames.load(std::memory_order_relaxed);
  snap.renderTotalNs =
      impl_->perfRenderTotalNs.exchange(0, std::memory_order_relaxed);
  snap.renderMaxNs =
      impl_->perfRenderMaxNs.exchange(0, std::memory_order_relaxed);
  snap.pullTotalNs =
      impl_->perfPullTotalNs.exchange(0, std::memory_order_relaxed);
  snap.pullMaxNs = impl_->perfPullMaxNs.exchange(0, std::memory_order_relaxed);
  snap.processMaxNs =
      impl_->perfProcessMaxNs.exchange(0, std::memory_order_relaxed);
  snap.pedalNamMaxNs =
      impl_->perfPedalNamMaxNs.exchange(0, std::memory_order_relaxed);
  snap.ampNamMaxNs =
      impl_->perfAmpNamMaxNs.exchange(0, std::memory_order_relaxed);
  snap.cabIrMaxNs =
      impl_->perfCabIrMaxNs.exchange(0, std::memory_order_relaxed);
  snap.maxCallbackGapNs =
      impl_->perfMaxGapNs.exchange(0, std::memory_order_relaxed);
  snap.overrunCount =
      impl_->perfOverrunCount.exchange(0, std::memory_order_relaxed);
  snap.nearOverrunCount =
      impl_->perfNearOverrunCount.exchange(0, std::memory_order_relaxed);
  snap.lateGapCount =
      impl_->perfLateGapCount.exchange(0, std::memory_order_relaxed);
  snap.pullErrorCount =
      impl_->perfPullErrorCount.exchange(0, std::memory_order_relaxed);
  snap.lastPullStatus =
      impl_->perfLastPullStatus.load(std::memory_order_relaxed);
  snap.xfadeCallbacks =
      impl_->perfXfadeCallbacks.exchange(0, std::memory_order_relaxed);

  snap.sampleRate = impl_->atomicSr.load(std::memory_order_relaxed);
  snap.ampLoaded = impl_->perfAmpLoaded.load(std::memory_order_relaxed);
  snap.pedalLoaded = impl_->perfPedalLoaded.load(std::memory_order_relaxed);
  snap.cabLoaded = impl_->perfCabLoaded.load(std::memory_order_relaxed);
  snap.ampResampling = impl_->perfAmpResampling.load(std::memory_order_relaxed);
  snap.pedalResampling =
      impl_->perfPedalResampling.load(std::memory_order_relaxed);
  snap.irTailPartitions =
      impl_->perfIrTailPartitions.load(std::memory_order_relaxed);
#if defined(__OPTIMIZE__)
  snap.dspOptimized = true;
#else
  snap.dspOptimized = false;
#endif

  snap.lifetimeCallbacks =
      impl_->perfLifeCallbacks.load(std::memory_order_relaxed);
  snap.lifetimeOverruns =
      impl_->perfLifeOverruns.load(std::memory_order_relaxed);
  snap.lifetimeLateGaps =
      impl_->perfLifeLateGaps.load(std::memory_order_relaxed);
  snap.lifetimePullErrors =
      impl_->perfLifePullErrors.load(std::memory_order_relaxed);
  snap.lifetimeMaxRenderNs =
      impl_->perfLifeMaxRenderNs.load(std::memory_order_relaxed);
  snap.lifetimeMaxGapNs =
      impl_->perfLifeMaxGapNs.load(std::memory_order_relaxed);
  return snap;
}

AmpRenderTelemetrySnapshot AmpSignalChain::peekRenderTelemetry() const {
  AmpRenderTelemetrySnapshot snap;
  snap.callbackCount = impl_->perfCallbackCount.load(std::memory_order_relaxed);
  const int32_t minF = impl_->perfMinFrames.load(std::memory_order_relaxed);
  snap.minFrames = (minF == std::numeric_limits<int32_t>::max()) ? 0 : minF;
  snap.maxFrames = impl_->perfMaxFrames.load(std::memory_order_relaxed);
  snap.lastFrames = impl_->perfLastFrames.load(std::memory_order_relaxed);
  snap.renderTotalNs = impl_->perfRenderTotalNs.load(std::memory_order_relaxed);
  snap.renderMaxNs = impl_->perfRenderMaxNs.load(std::memory_order_relaxed);
  snap.pullTotalNs = impl_->perfPullTotalNs.load(std::memory_order_relaxed);
  snap.pullMaxNs = impl_->perfPullMaxNs.load(std::memory_order_relaxed);
  snap.processMaxNs = impl_->perfProcessMaxNs.load(std::memory_order_relaxed);
  snap.pedalNamMaxNs = impl_->perfPedalNamMaxNs.load(std::memory_order_relaxed);
  snap.ampNamMaxNs = impl_->perfAmpNamMaxNs.load(std::memory_order_relaxed);
  snap.cabIrMaxNs = impl_->perfCabIrMaxNs.load(std::memory_order_relaxed);
  snap.maxCallbackGapNs = impl_->perfMaxGapNs.load(std::memory_order_relaxed);
  snap.overrunCount = impl_->perfOverrunCount.load(std::memory_order_relaxed);
  snap.nearOverrunCount =
      impl_->perfNearOverrunCount.load(std::memory_order_relaxed);
  snap.lateGapCount = impl_->perfLateGapCount.load(std::memory_order_relaxed);
  snap.pullErrorCount =
      impl_->perfPullErrorCount.load(std::memory_order_relaxed);
  snap.lastPullStatus =
      impl_->perfLastPullStatus.load(std::memory_order_relaxed);
  snap.xfadeCallbacks =
      impl_->perfXfadeCallbacks.load(std::memory_order_relaxed);

  snap.sampleRate = impl_->atomicSr.load(std::memory_order_relaxed);
  snap.ampLoaded = impl_->perfAmpLoaded.load(std::memory_order_relaxed);
  snap.pedalLoaded = impl_->perfPedalLoaded.load(std::memory_order_relaxed);
  snap.cabLoaded = impl_->perfCabLoaded.load(std::memory_order_relaxed);
  snap.ampResampling = impl_->perfAmpResampling.load(std::memory_order_relaxed);
  snap.pedalResampling =
      impl_->perfPedalResampling.load(std::memory_order_relaxed);
  snap.irTailPartitions =
      impl_->perfIrTailPartitions.load(std::memory_order_relaxed);
#if defined(__OPTIMIZE__)
  snap.dspOptimized = true;
#else
  snap.dspOptimized = false;
#endif

  snap.lifetimeCallbacks =
      impl_->perfLifeCallbacks.load(std::memory_order_relaxed);
  snap.lifetimeOverruns =
      impl_->perfLifeOverruns.load(std::memory_order_relaxed);
  snap.lifetimeLateGaps =
      impl_->perfLifeLateGaps.load(std::memory_order_relaxed);
  snap.lifetimePullErrors =
      impl_->perfLifePullErrors.load(std::memory_order_relaxed);
  snap.lifetimeMaxRenderNs =
      impl_->perfLifeMaxRenderNs.load(std::memory_order_relaxed);
  snap.lifetimeMaxGapNs =
      impl_->perfLifeMaxGapNs.load(std::memory_order_relaxed);
  return snap;
}

void AmpSignalChain::resetRenderTelemetry() {
  (void)drainRenderTelemetry();
  impl_->perfLastFrames.store(0, std::memory_order_relaxed);
  impl_->perfLastPullStatus.store(0, std::memory_order_relaxed);
  impl_->perfLifeCallbacks.store(0, std::memory_order_relaxed);
  impl_->perfLifeOverruns.store(0, std::memory_order_relaxed);
  impl_->perfLifeLateGaps.store(0, std::memory_order_relaxed);
  impl_->perfLifePullErrors.store(0, std::memory_order_relaxed);
  impl_->perfLifeMaxRenderNs.store(0, std::memory_order_relaxed);
  impl_->perfLifeMaxGapNs.store(0, std::memory_order_relaxed);
}

AmpMetersSnapshot AmpSignalChain::readMeters(bool resetClip) {
  AmpMetersSnapshot snap;
  // Drain peak-hold accumulators so every transient between UI polls is
  // reported exactly once (audio thread max-accumulates via atomicMaxFloat).
  snap.inputPeakLinear =
      impl_->inPeak.exchange(0.0f, std::memory_order_relaxed);
  snap.inputRmsLinear = impl_->inRms.load(std::memory_order_relaxed);
  snap.inputClipped =
      resetClip ? impl_->inClip.exchange(false, std::memory_order_relaxed)
                : impl_->inClip.load(std::memory_order_relaxed);
  snap.outputPeakLinear =
      impl_->outPeak.exchange(0.0f, std::memory_order_relaxed);
  snap.outputRmsLinear = impl_->outRms.load(std::memory_order_relaxed);
  snap.limiterActive =
      resetClip ? impl_->limiterHit.exchange(false, std::memory_order_relaxed)
                : impl_->limiterHit.load(std::memory_order_relaxed);
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  snap.recordedDISeconds = static_cast<float>(impl_->diRecordedLength.load(
                               std::memory_order_relaxed)) /
                           static_cast<float>(curSr > 1000.0 ? curSr : 48000.0);
  snap.isRecordingDI = impl_->recordingNow.load(std::memory_order_relaxed);
  snap.rawInputPeakLinear =
      impl_->rawInPeak.exchange(0.0f, std::memory_order_relaxed);
  snap.rawInputRmsLinear = impl_->rawInRms.load(std::memory_order_relaxed);
  return snap;
}

TunerReading AmpSignalChain::computeTunerReading() {
  TunerReading res;
  const double curSr = impl_->atomicSr.load(std::memory_order_acquire);
  const double safeSr = curSr > 1000.0 ? curSr : 48000.0;
  constexpr int kWin = 2048;
  constexpr int kHalf =
      kWin /
      2;  // Up to tau = 1024 (~46.9 Hz @ 48 kHz, covers low guitar B1/E2!)
  std::array<float, kWin> buf{};

  const uint32_t wp = impl_->tunerWritePos.load(std::memory_order_acquire);
  double energy = 0.0;
  for (int i = 0; i < kWin; ++i) {
    const float s =
        impl_->tunerRing[(wp - kWin + i) & (Impl::kTunerRingSize - 1)];
    buf[i] = s;
    energy += static_cast<double>(s) * s;
  }
  const float rms = static_cast<float>(std::sqrt(energy / kWin));
  if (rms < 0.0025f) return res;  // Too quiet

  // YIN difference function + Cumulative Mean Normalized Difference (CMNDF)
  const int minTau = std::max(16, static_cast<int>(safeSr / 1400.0));
  const int maxTau = std::min(kHalf - 2, static_cast<int>(safeSr / 55.0));
  std::array<float, kHalf> cmnd{};
  cmnd[0] = 1.0f;
  float runningSum = 0.0f;
  for (int tau = 1; tau <= maxTau; ++tau) {
    float diff = 0.0f;
    for (int j = 0; j < kHalf; ++j) {
      const float d = buf[j] - buf[j + tau];
      diff += d * d;
    }
    runningSum += diff;
    cmnd[tau] = (runningSum > 1e-12f)
                    ? (diff * static_cast<float>(tau) / runningSum)
                    : 1.0f;
  }

  // First local minimum below YIN threshold 0.15
  int bestTau = -1;
  float bestVal = 1.0f;
  for (int tau = minTau; tau < maxTau; ++tau) {
    if (cmnd[tau] < 0.15f) {
      while (tau + 1 < maxTau && cmnd[tau + 1] < cmnd[tau]) ++tau;
      bestTau = tau;
      bestVal = cmnd[tau];
      break;
    }
    if (cmnd[tau] < bestVal) {
      bestVal = cmnd[tau];
      bestTau = tau;
    }
  }

  if (bestTau <= minTau || bestTau >= maxTau - 1 || bestVal > 0.25f) return res;

  // Parabolic interpolation around bestTau for sub-cent precision
  const float s0 = cmnd[bestTau - 1];
  const float s1 = cmnd[bestTau];
  const float s2 = cmnd[bestTau + 1];
  const float denom = 2.0f * (2.0f * s1 - s2 - s0);
  const float delta = (std::fabs(denom) > 1e-9f)
                          ? std::clamp((s2 - s0) / denom, -0.5f, 0.5f)
                          : 0.0f;
  const double refinedTau =
      static_cast<double>(bestTau) + static_cast<double>(delta);

  const float freq = static_cast<float>(safeSr / refinedTau);
  const float midiExact = 69.0f + 12.0f * std::log2(freq / 440.0f);
  const int midiRounded = static_cast<int>(std::lround(midiExact));

  res.valid = true;
  res.frequencyHz = freq;
  res.midiNote = midiRounded;
  res.centsOffset = (midiExact - static_cast<float>(midiRounded)) * 100.0f;
  res.confidence = std::clamp(1.0f - bestVal, 0.0f, 1.0f);
  return res;
}

}  // namespace miniplayer::amp

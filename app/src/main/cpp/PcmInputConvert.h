#ifndef MINIPLAYER_AMP_DSP_PCM_INPUT_CONVERT_H_
#define MINIPLAYER_AMP_DSP_PCM_INPUT_CONVERT_H_

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>

namespace miniplayer::amp {

/// Mirrors AAudio `aaudio_format_t` numeric values so host tests and
/// `AndroidAudioEngine` share the exact same PCM decoding path without
/// requiring Android NDK headers on host builds.
enum class InputSampleFormat : int32_t {
  Unspecified = 0,
  PcmI16 = 1,
  PcmFloat = 2,
  PcmI24Packed = 3,
  PcmI32 = 4,
};

inline bool isSupportedInputFormat(InputSampleFormat fmt) {
  return fmt == InputSampleFormat::PcmFloat ||
         fmt == InputSampleFormat::PcmI32 ||
         fmt == InputSampleFormat::PcmI24Packed ||
         fmt == InputSampleFormat::PcmI16;
}

inline float decodeSignedI24LittleEndian(const uint8_t* p) {
  int32_t v = static_cast<int32_t>(p[0]) | (static_cast<int32_t>(p[1]) << 8) |
              (static_cast<int32_t>(p[2]) << 16);
  if (v & 0x800000) v |= ~0xFFFFFF;
  return static_cast<float>(v) * (1.0f / 8388608.0f);
}

/// Deinterleaves and normalizes `numFrames` starting at `frameOffset` from an
/// AAudio input buffer of `channels >= 1` into planar stereo float buffers
/// `outL` / `outR` (`channels == 1` duplicates mono into both L and R;
/// `channels >= 2` extracts channel 0 -> L and channel 1 -> R).
/// Strictly lock-free and allocation-free (RT callback safe).
inline bool deinterleaveInputToStereoFloat(InputSampleFormat fmt,
                                           const void* src,
                                           int32_t frameOffset,
                                           int32_t numFrames, int32_t channels,
                                           float* outL, float* outR) {
  if (src == nullptr || outL == nullptr || outR == nullptr || numFrames <= 0 ||
      channels <= 0 || frameOffset < 0) {
    return false;
  }
  const size_t ch = static_cast<size_t>(channels);
  const size_t baseSample = static_cast<size_t>(frameOffset) * ch;

  switch (fmt) {
    case InputSampleFormat::PcmFloat: {
      const auto* p = static_cast<const float*>(src) + baseSample;
      if (channels == 1) {
        for (int32_t i = 0; i < numFrames; ++i) {
          const float s = p[i];
          outL[i] = s;
          outR[i] = s;
        }
      } else {
        for (int32_t i = 0; i < numFrames; ++i) {
          const size_t idx = static_cast<size_t>(i) * ch;
          outL[i] = p[idx];
          outR[i] = p[idx + 1];
        }
      }
      return true;
    }
    case InputSampleFormat::PcmI32: {
      constexpr float kScale = 1.0f / 2147483648.0f;
      const auto* p = static_cast<const int32_t*>(src) + baseSample;
      if (channels == 1) {
        for (int32_t i = 0; i < numFrames; ++i) {
          const float s = static_cast<float>(p[i]) * kScale;
          outL[i] = s;
          outR[i] = s;
        }
      } else {
        for (int32_t i = 0; i < numFrames; ++i) {
          const size_t idx = static_cast<size_t>(i) * ch;
          outL[i] = static_cast<float>(p[idx]) * kScale;
          outR[i] = static_cast<float>(p[idx + 1]) * kScale;
        }
      }
      return true;
    }
    case InputSampleFormat::PcmI24Packed: {
      const auto* p = static_cast<const uint8_t*>(src) + baseSample * 3u;
      if (channels == 1) {
        for (int32_t i = 0; i < numFrames; ++i) {
          const float s =
              decodeSignedI24LittleEndian(p + static_cast<size_t>(i) * 3u);
          outL[i] = s;
          outR[i] = s;
        }
      } else {
        const size_t frameStrideBytes = ch * 3u;
        for (int32_t i = 0; i < numFrames; ++i) {
          const uint8_t* frame = p + static_cast<size_t>(i) * frameStrideBytes;
          outL[i] = decodeSignedI24LittleEndian(frame);
          outR[i] = decodeSignedI24LittleEndian(frame + 3u);
        }
      }
      return true;
    }
    case InputSampleFormat::PcmI16: {
      constexpr float kScale = 1.0f / 32768.0f;
      const auto* p = static_cast<const int16_t*>(src) + baseSample;
      if (channels == 1) {
        for (int32_t i = 0; i < numFrames; ++i) {
          const float s = static_cast<float>(p[i]) * kScale;
          outL[i] = s;
          outR[i] = s;
        }
      } else {
        for (int32_t i = 0; i < numFrames; ++i) {
          const size_t idx = static_cast<size_t>(i) * ch;
          outL[i] = static_cast<float>(p[idx]) * kScale;
          outR[i] = static_cast<float>(p[idx + 1]) * kScale;
        }
      }
      return true;
    }
    case InputSampleFormat::Unspecified:
      return false;
  }
  return false;
}

inline void encodeSignedI24LittleEndian(float sample, uint8_t* dst) {
  const float safe = std::isfinite(sample) ? sample : 0.0f;
  const float clamped = std::clamp(safe, -1.0f, 1.0f);
  int32_t v = static_cast<int32_t>(std::lrintf(clamped * 8388607.0f));
  v = std::clamp<int32_t>(v, -8388608, 8388607);
  dst[0] = static_cast<uint8_t>(v & 0xFF);
  dst[1] = static_cast<uint8_t>((v >> 8) & 0xFF);
  dst[2] = static_cast<uint8_t>((v >> 16) & 0xFF);
}

/// Interleaves and encodes planar stereo float buffers `inL` / `inR` into an
/// AAudio output buffer of `channels >= 1` in native hardware format
/// (`PcmFloat`, `PcmI32`, `PcmI24Packed`, or `PcmI16`). Allows `openOutput()`
/// to negotiate `AAUDIO_FORMAT_UNSPECIFIED` for MMAP EXCLUSIVE / SHARED USB
/// DACs that only expose integer PCM hardware formats.
/// Strictly lock-free and allocation-free (RT callback safe).
inline bool interleaveStereoFloatToOutput(InputSampleFormat fmt,
                                          const float* inL, const float* inR,
                                          int32_t numFrames, int32_t channels,
                                          void* dst, int32_t dstFrameOffset = 0) {
  if (dst == nullptr || inL == nullptr || inR == nullptr || numFrames <= 0 ||
      channels <= 0 || dstFrameOffset < 0) {
    return false;
  }
  const size_t ch = static_cast<size_t>(channels);
  const size_t baseSample = static_cast<size_t>(dstFrameOffset) * ch;

  switch (fmt) {
    case InputSampleFormat::PcmFloat: {
      auto* p = static_cast<float*>(dst) + baseSample;
      if (channels == 2) {
        for (int32_t i = 0; i < numFrames; ++i) {
          p[2 * i] = inL[i];
          p[2 * i + 1] = inR[i];
        }
      } else if (channels == 1) {
        for (int32_t i = 0; i < numFrames; ++i) {
          p[i] = 0.5f * (inL[i] + inR[i]);
        }
      } else {
        for (int32_t i = 0; i < numFrames; ++i) {
          float* f = p + static_cast<size_t>(i) * ch;
          f[0] = inL[i];
          f[1] = inR[i];
          for (int32_t c = 2; c < channels; ++c) f[c] = 0.0f;
        }
      }
      return true;
    }
    case InputSampleFormat::PcmI16: {
      auto* p = static_cast<int16_t*>(dst) + baseSample;
      auto toI16 = [](float s) -> int16_t {
        const float safe = std::isfinite(s) ? s : 0.0f;
        const float clamped = std::clamp(safe, -1.0f, 1.0f);
        const long v = std::lrintf(clamped * 32767.0f);
        return static_cast<int16_t>(std::clamp<long>(v, -32768, 32767));
      };
      if (channels == 2) {
        for (int32_t i = 0; i < numFrames; ++i) {
          p[2 * i] = toI16(inL[i]);
          p[2 * i + 1] = toI16(inR[i]);
        }
      } else if (channels == 1) {
        for (int32_t i = 0; i < numFrames; ++i) {
          p[i] = toI16(0.5f * (inL[i] + inR[i]));
        }
      } else {
        for (int32_t i = 0; i < numFrames; ++i) {
          int16_t* f = p + static_cast<size_t>(i) * ch;
          f[0] = toI16(inL[i]);
          f[1] = toI16(inR[i]);
          for (int32_t c = 2; c < channels; ++c) f[c] = 0;
        }
      }
      return true;
    }
    case InputSampleFormat::PcmI24Packed: {
      auto* p = static_cast<uint8_t*>(dst) + baseSample * 3u;
      if (channels == 2) {
        for (int32_t i = 0; i < numFrames; ++i) {
          uint8_t* frame = p + static_cast<size_t>(i) * 6u;
          encodeSignedI24LittleEndian(inL[i], frame);
          encodeSignedI24LittleEndian(inR[i], frame + 3u);
        }
      } else if (channels == 1) {
        for (int32_t i = 0; i < numFrames; ++i) {
          encodeSignedI24LittleEndian(0.5f * (inL[i] + inR[i]),
                                      p + static_cast<size_t>(i) * 3u);
        }
      } else {
        const size_t frameBytes = ch * 3u;
        for (int32_t i = 0; i < numFrames; ++i) {
          uint8_t* frame = p + static_cast<size_t>(i) * frameBytes;
          encodeSignedI24LittleEndian(inL[i], frame);
          encodeSignedI24LittleEndian(inR[i], frame + 3u);
          for (size_t b = 6u; b < frameBytes; ++b) frame[b] = 0;
        }
      }
      return true;
    }
    case InputSampleFormat::PcmI32: {
      auto* p = static_cast<int32_t*>(dst) + baseSample;
      auto toI32 = [](float s) -> int32_t {
        const double safe = std::isfinite(s) ? static_cast<double>(s) : 0.0;
        const double clamped = std::clamp<double>(safe, -1.0, 1.0);
        const int64_t v = std::llround(clamped * 2147483647.0);
        return static_cast<int32_t>(std::clamp<int64_t>(v, -2147483648LL, 2147483647LL));
      };
      if (channels == 2) {
        for (int32_t i = 0; i < numFrames; ++i) {
          p[2 * i] = toI32(inL[i]);
          p[2 * i + 1] = toI32(inR[i]);
        }
      } else if (channels == 1) {
        for (int32_t i = 0; i < numFrames; ++i) {
          p[i] = toI32(0.5f * (inL[i] + inR[i]));
        }
      } else {
        for (int32_t i = 0; i < numFrames; ++i) {
          int32_t* f = p + static_cast<size_t>(i) * ch;
          f[0] = toI32(inL[i]);
          f[1] = toI32(inR[i]);
          for (int32_t c = 2; c < channels; ++c) f[c] = 0;
        }
      }
      return true;
    }
    case InputSampleFormat::Unspecified:
      return false;
  }
  return false;
}

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_PCM_INPUT_CONVERT_H_

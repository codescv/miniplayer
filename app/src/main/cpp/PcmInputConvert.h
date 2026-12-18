#ifndef MINIPLAYER_AMP_DSP_PCM_INPUT_CONVERT_H_
#define MINIPLAYER_AMP_DSP_PCM_INPUT_CONVERT_H_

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

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_PCM_INPUT_CONVERT_H_

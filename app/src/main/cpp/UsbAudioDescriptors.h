#ifndef MINIPLAYER_AMP_DSP_USB_AUDIO_DESCRIPTORS_H_
#define MINIPLAYER_AMP_DSP_USB_AUDIO_DESCRIPTORS_H_

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <sstream>
#include <string>
#include <vector>

#include "PcmInputConvert.h"

namespace miniplayer::amp {

/// Parsed view of one USB Audio Streaming alternate setting (UAC1/UAC2).
struct UsbAudioAltSetting {
  int32_t interfaceNumber = -1;
  int32_t alternateSetting = 0;
  int32_t uacVersion = 1;  // 1 = UAC1 (protocol 0x00), 2 = UAC2 (protocol 0x20)
  bool isInput = false;
  uint16_t formatTag = 0;     // UAC1: 0x0001 = PCM
  uint8_t formatType = 0;     // 0x01 = FORMAT_TYPE_I
  int32_t channels = 0;
  int32_t subframeSize = 0;   // bytes per sample slot (2, 3, 4)
  int32_t bitResolution = 0;  // 16, 24, 32
  bool continuousRates = false;
  int32_t minSampleRate = 0;
  int32_t maxSampleRate = 0;
  std::vector<int32_t> discreteSampleRates;
  uint8_t dataEpAddress = 0;
  uint8_t feedbackEpAddress = 0;
  uint8_t syncType = 0;  // 0=None, 1=Async, 2=Adaptive, 3=Sync
  int32_t maxPacketSize = 0;
  uint8_t bInterval = 1;
  bool supportsSamFreqControl = false;

  bool supportsSampleRate(int32_t rate) const {
    if (rate <= 0) return false;
    if (continuousRates) {
      return rate >= minSampleRate && rate <= maxSampleRate;
    }
    return std::find(discreteSampleRates.begin(), discreteSampleRates.end(),
                     rate) != discreteSampleRates.end();
  }

  InputSampleFormat pcmFormat() const {
    switch (subframeSize) {
      case 2:
        return InputSampleFormat::PcmI16;
      case 3:
        return InputSampleFormat::PcmI24Packed;
      case 4:
        return InputSampleFormat::PcmI32;
      default:
        return InputSampleFormat::Unspecified;
    }
  }

  bool isValidUac1Pcm() const {
    return uacVersion == 1 && formatTag == 0x0001 && formatType == 0x01 &&
           channels >= 1 && channels <= 16 &&
           pcmFormat() != InputSampleFormat::Unspecified &&
           bitResolution == subframeSize * 8 &&
           dataEpAddress != 0 && maxPacketSize > 0;
  }
};

struct ParsedUsbAudioDevice {
  uint16_t vendorId = 0;
  uint16_t productId = 0;
  int32_t audioControlInterface = -1;
  int32_t uacVersion = 0;  // 0 = none/unknown, 1 = UAC1, 2 = UAC2
  std::vector<UsbAudioAltSetting> altSettings;
};

/// Selected full-duplex UAC1 streaming configuration ready for usbdevfs ISO I/O.
struct DirectUsbFullDuplexPlan {
  bool valid = false;
  int32_t uacVersion = 0;
  uint16_t vendorId = 0;
  uint16_t productId = 0;
  int32_t audioControlInterface = -1;
  int32_t sampleRate = 0;
  UsbAudioAltSetting inputAlt;
  UsbAudioAltSetting outputAlt;
  std::string errorMessage;
  std::string diagnosticSummary;
};

namespace usb_detail {

inline uint16_t readU16Le(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

inline int32_t readU24Le(const uint8_t* p) {
  return static_cast<int32_t>(p[0]) | (static_cast<int32_t>(p[1]) << 8) |
         (static_cast<int32_t>(p[2]) << 16);
}

inline int32_t decodeIsoMaxPacketSize(uint16_t raw) {
  const int32_t base = static_cast<int32_t>(raw & 0x07FFu);
  const int32_t mult = 1 + static_cast<int32_t>((raw >> 11) & 0x03u);
  return base * mult;
}

inline std::string hex4(uint16_t v) {
  char buf[8];
  std::snprintf(buf, sizeof(buf), "%04x", static_cast<unsigned>(v));
  return std::string(buf);
}

inline std::string hex2(uint8_t v) {
  char buf[8];
  std::snprintf(buf, sizeof(buf), "0x%02x", static_cast<unsigned>(v));
  return std::string(buf);
}

inline int32_t maxFramesPerFullSpeedPacket(int32_t sampleRate) {
  return (sampleRate + 999) / 1000;
}

inline bool altFitsRate(const UsbAudioAltSetting& alt, int32_t rate) {
  if (!alt.isValidUac1Pcm() || !alt.supportsSampleRate(rate)) return false;
  const int32_t minNeededBytes =
      maxFramesPerFullSpeedPacket(rate) * alt.channels * alt.subframeSize;
  return minNeededBytes > 0 && minNeededBytes <= alt.maxPacketSize;
}

inline int32_t scoreInputAlt(const UsbAudioAltSetting& alt) {
  int32_t score = 0;
  if (alt.bitResolution == 24 && alt.subframeSize == 3) {
    score += 400;  // Native packed 24-bit (e.g. RODE AI-1)
  } else if (alt.subframeSize == 4) {
    score += 350;  // 32-bit or 24-in-32 MSB-justified
  } else if (alt.subframeSize == 2) {
    score += 150;  // 16-bit fallback
  }
  if (alt.channels == 1 || alt.channels == 2) {
    score += 200;
  } else if (alt.channels > 2) {
    score += std::max<int32_t>(0, 120 - alt.channels * 10);
  }
  return score;
}

inline int32_t scoreOutputAlt(const UsbAudioAltSetting& alt) {
  int32_t score = 0;
  if (alt.channels == 2) {
    score += 1000;  // Stereo output strongly preferred
  } else if (alt.channels > 2) {
    score += std::max<int32_t>(200, 600 - alt.channels * 20);
  } else if (alt.channels == 1) {
    score += 100;
  }
  if (alt.bitResolution == 24 && alt.subframeSize == 3) {
    score += 400;
  } else if (alt.subframeSize == 4) {
    score += 350;
  } else if (alt.subframeSize == 2) {
    score += 150;
  }
  return score;
}

}  // namespace usb_detail

/// Parses raw USB descriptors returned by Android `UsbDeviceConnection.getRawDescriptors()`.
/// Bounds-checked against truncated or malformed vendor descriptors.
inline ParsedUsbAudioDevice parseUsbAudioDescriptors(const uint8_t* data,
                                                     size_t size) {
  ParsedUsbAudioDevice dev;
  if (data == nullptr || size < 2) return dev;

  constexpr uint8_t kDescDevice = 0x01;
  constexpr uint8_t kDescConfig = 0x02;
  constexpr uint8_t kDescInterface = 0x04;
  constexpr uint8_t kDescEndpoint = 0x05;
  constexpr uint8_t kDescCsInterface = 0x24;
  constexpr uint8_t kDescCsEndpoint = 0x25;

  constexpr uint8_t kClassAudio = 0x01;
  constexpr uint8_t kSubClassAudioControl = 0x01;
  constexpr uint8_t kSubClassAudioStreaming = 0x02;
  constexpr uint8_t kProtoUac2 = 0x20;
  constexpr uint8_t kProtoUac3 = 0x30;

  int32_t configCount = 0;
  bool inAudioStreamingAlt = false;
  bool lastEpWasData = false;
  UsbAudioAltSetting currentAlt;

  auto flushCurrentAlt = [&]() {
    if (inAudioStreamingAlt && currentAlt.interfaceNumber >= 0 &&
        currentAlt.alternateSetting > 0 && currentAlt.dataEpAddress != 0) {
      dev.altSettings.push_back(currentAlt);
    }
    inAudioStreamingAlt = false;
    lastEpWasData = false;
    currentAlt = UsbAudioAltSetting{};
  };

  size_t pos = 0;
  while (pos + 2 <= size) {
    const uint8_t bLength = data[pos];
    const uint8_t bType = data[pos + 1];
    if (bLength < 2 || pos + bLength > size) break;

    const uint8_t* d = data + pos;
    if (bType == kDescDevice && bLength >= 18) {
      dev.vendorId = usb_detail::readU16Le(d + 8);
      dev.productId = usb_detail::readU16Le(d + 10);
    } else if (bType == kDescConfig && bLength >= 9) {
      flushCurrentAlt();
      ++configCount;
      // Stop after the first configuration if it already exposed audio interfaces.
      if (configCount > 1 && (dev.audioControlInterface >= 0 || !dev.altSettings.empty())) {
        break;
      }
    } else if (bType == kDescInterface && bLength >= 9) {
      flushCurrentAlt();
      const uint8_t ifNum = d[2];
      const uint8_t altNum = d[3];
      const uint8_t numEps = d[4];
      const uint8_t ifClass = d[5];
      const uint8_t ifSubClass = d[6];
      const uint8_t ifProto = d[7];

      if (ifClass == kClassAudio) {
        const int32_t ver = (ifProto == kProtoUac3)
                                ? 3
                                : ((ifProto == kProtoUac2) ? 2 : 1);
        if (ifSubClass == kSubClassAudioControl) {
          if (dev.audioControlInterface < 0) {
            dev.audioControlInterface = static_cast<int32_t>(ifNum);
          }
          dev.uacVersion = std::max(dev.uacVersion, ver);
        } else if (ifSubClass == kSubClassAudioStreaming) {
          dev.uacVersion = std::max(dev.uacVersion, ver);
          if (altNum > 0 && numEps > 0) {
            inAudioStreamingAlt = true;
            currentAlt = UsbAudioAltSetting{};
            currentAlt.interfaceNumber = static_cast<int32_t>(ifNum);
            currentAlt.alternateSetting = static_cast<int32_t>(altNum);
            currentAlt.uacVersion = ver;
          }
        }
      }
    } else if (inAudioStreamingAlt && bType == kDescCsInterface && bLength >= 4) {
      const uint8_t subtype = d[2];
      if (currentAlt.uacVersion == 1) {
        if (subtype == 0x01 && bLength >= 7) {
          // UAC1 AS_GENERAL
          currentAlt.formatTag = usb_detail::readU16Le(d + 5);
        } else if (subtype == 0x02 && bLength >= 8) {
          // UAC1 FORMAT_TYPE
          currentAlt.formatType = d[3];
          if (currentAlt.formatType == 0x01) {
            currentAlt.channels = static_cast<int32_t>(d[4]);
            currentAlt.subframeSize = static_cast<int32_t>(d[5]);
            currentAlt.bitResolution = static_cast<int32_t>(d[6]);
            const uint8_t samFreqType = d[7];
            currentAlt.discreteSampleRates.clear();
            if (samFreqType == 0 && bLength >= 14) {
              currentAlt.continuousRates = true;
              currentAlt.minSampleRate = usb_detail::readU24Le(d + 8);
              currentAlt.maxSampleRate = usb_detail::readU24Le(d + 11);
            } else if (samFreqType > 0) {
              currentAlt.continuousRates = false;
              const size_t maxEntries = (bLength - 8u) / 3u;
              const size_t count =
                  std::min<size_t>(static_cast<size_t>(samFreqType), maxEntries);
              currentAlt.discreteSampleRates.reserve(count);
              for (size_t i = 0; i < count; ++i) {
                const int32_t sr = usb_detail::readU24Le(d + 8u + i * 3u);
                if (sr > 0) currentAlt.discreteSampleRates.push_back(sr);
              }
            }
          }
        }
      } else if (currentAlt.uacVersion == 2) {
        if (subtype == 0x01 && bLength >= 16) {
          // UAC2 AS_GENERAL: bmFormats (u32 at offset 6), bNrChannels (offset 10)
          const uint32_t bmFormats =
              static_cast<uint32_t>(d[6]) | (static_cast<uint32_t>(d[7]) << 8) |
              (static_cast<uint32_t>(d[8]) << 16) | (static_cast<uint32_t>(d[9]) << 24);
          currentAlt.formatTag = (bmFormats & 0x01u) ? 0x0001 : 0;
          currentAlt.channels = static_cast<int32_t>(d[10]);
        } else if (subtype == 0x02 && bLength >= 6) {
          // UAC2 FORMAT_TYPE_I: bSubslotSize (offset 4), bBitResolution (offset 5)
          currentAlt.formatType = d[3];
          currentAlt.subframeSize = static_cast<int32_t>(d[4]);
          currentAlt.bitResolution = static_cast<int32_t>(d[5]);
        }
      }
    } else if (inAudioStreamingAlt && bType == kDescEndpoint && bLength >= 7) {
      const uint8_t epAddr = d[2];
      const uint8_t bmAttr = d[3];
      const uint8_t xferType = bmAttr & 0x03u;
      if (xferType == 0x01u) {  // Isochronous
        const uint8_t usageType = (bmAttr >> 4) & 0x03u;
        // USB 2.0 marks feedback endpoints with usageType==1; USB 1.1 / UAC 1.0
        // (§4.6.2.1) sets bmAttributes=0x01 (usageType==0) and links them via
        // the data endpoint's `bSynchAddress` (offset 8). Never let a feedback
        // endpoint overwrite an already-parsed data endpoint.
        const bool isFeedback =
            (usageType == 0x01u) ||
            (currentAlt.feedbackEpAddress != 0 && epAddr == currentAlt.feedbackEpAddress) ||
            (currentAlt.dataEpAddress != 0);
        if (isFeedback) {
          if (currentAlt.feedbackEpAddress == 0) {
            currentAlt.feedbackEpAddress = epAddr;
          }
          lastEpWasData = false;
        } else {
          currentAlt.dataEpAddress = epAddr;
          currentAlt.isInput = (epAddr & 0x80u) != 0;
          currentAlt.syncType = (bmAttr >> 2) & 0x03u;
          currentAlt.maxPacketSize =
              usb_detail::decodeIsoMaxPacketSize(usb_detail::readU16Le(d + 4));
          currentAlt.bInterval = d[6] > 0 ? d[6] : 1;
          if (bLength >= 9 && d[8] != 0) {
            currentAlt.feedbackEpAddress = d[8];
          }
          lastEpWasData = true;
        }
      }
    } else if (inAudioStreamingAlt && lastEpWasData && bType == kDescCsEndpoint && bLength >= 4) {
      if (d[2] == 0x01) {  // EP_GENERAL
        currentAlt.supportsSamFreqControl = (d[3] & 0x01u) != 0;
      }
    }

    pos += bLength;
  }

  flushCurrentAlt();
  return dev;
}

inline std::string formatUsbAudioDescriptorSummary(
    const ParsedUsbAudioDevice& dev) {
  std::ostringstream oss;
  oss << "vid=" << usb_detail::hex4(dev.vendorId)
      << " pid=" << usb_detail::hex4(dev.productId)
      << " uac=" << dev.uacVersion << " ac=" << dev.audioControlInterface
      << " alts=" << dev.altSettings.size();
  int shown = 0;
  for (const auto& a : dev.altSettings) {
    if (shown >= 6) {
      oss << " ...";
      break;
    }
    oss << " [" << (a.isInput ? "IN" : "OUT") << " if" << a.interfaceNumber
        << "/a" << a.alternateSetting << " " << a.channels << "ch/"
        << a.bitResolution << "b(" << a.subframeSize << "B) ep="
        << usb_detail::hex2(a.dataEpAddress) << " pkt=" << a.maxPacketSize;
    if (a.feedbackEpAddress != 0) {
      oss << " fb=" << usb_detail::hex2(a.feedbackEpAddress);
    }
    if (a.continuousRates) {
      oss << " sr=" << a.minSampleRate << ".." << a.maxSampleRate;
    } else if (!a.discreteSampleRates.empty()) {
      oss << " sr=";
      for (size_t i = 0; i < a.discreteSampleRates.size() && i < 4; ++i) {
        if (i > 0) oss << ",";
        oss << a.discreteSampleRates[i];
      }
    }
    oss << "]";
    ++shown;
  }
  return oss.str();
}

/// Selects the highest-quality UAC1 full-duplex PCM configuration (preferring
/// 48 kHz and 24-bit packed / 32-bit over 16-bit, stereo output).
inline DirectUsbFullDuplexPlan selectDirectUsbUac1Plan(
    const ParsedUsbAudioDevice& dev, int32_t preferredSampleRate = 48000) {
  DirectUsbFullDuplexPlan plan;
  plan.uacVersion = dev.uacVersion;
  plan.vendorId = dev.vendorId;
  plan.productId = dev.productId;
  plan.audioControlInterface = dev.audioControlInterface;
  plan.diagnosticSummary = formatUsbAudioDescriptorSummary(dev);

  if (dev.altSettings.empty()) {
    plan.errorMessage = "No USB Audio Streaming interfaces found in descriptor";
    return plan;
  }

  std::vector<const UsbAudioAltSetting*> uac1Ins;
  std::vector<const UsbAudioAltSetting*> uac1Outs;
  bool sawUac2Or3 = (dev.uacVersion >= 2);
  for (const auto& a : dev.altSettings) {
    if (a.uacVersion >= 2) sawUac2Or3 = true;
    if (!a.isValidUac1Pcm()) continue;
    if (a.isInput) {
      uac1Ins.push_back(&a);
    } else {
      uac1Outs.push_back(&a);
    }
  }

  if (uac1Ins.empty() || uac1Outs.empty()) {
    if (sawUac2Or3) {
      plan.errorMessage =
          "UAC" + std::to_string(std::max<int32_t>(2, dev.uacVersion)) +
          " USB audio interface detected (Step 1 Direct USB prototype supports UAC1; falling back to AAudio)";
    } else if (uac1Ins.empty() && uac1Outs.empty()) {
      plan.errorMessage = "No compatible UAC1 PCM input/output endpoints found";
    } else if (uac1Ins.empty()) {
      plan.errorMessage = "USB audio device has no UAC1 PCM input endpoint (output-only DAC)";
    } else {
      plan.errorMessage = "USB audio device has no UAC1 PCM output endpoint (input-only mic)";
    }
    return plan;
  }

  // Build ordered sample rate candidates (prefer 48 kHz for zero NAM/IR resampling).
  std::vector<int32_t> candidates;
  auto pushUniqueRate = [&](int32_t r) {
    if (r < 8000 || r > 192000) return;
    if (std::find(candidates.begin(), candidates.end(), r) == candidates.end()) {
      candidates.push_back(r);
    }
  };
  pushUniqueRate(preferredSampleRate);
  pushUniqueRate(48000);
  pushUniqueRate(44100);
  pushUniqueRate(96000);
  pushUniqueRate(88200);
  for (const auto* a : uac1Ins) {
    for (int32_t r : a->discreteSampleRates) pushUniqueRate(r);
  }

  for (int32_t rate : candidates) {
    const UsbAudioAltSetting* bestIn = nullptr;
    int32_t bestInScore = -1;
    for (const auto* a : uac1Ins) {
      if (!usb_detail::altFitsRate(*a, rate)) continue;
      const int32_t sc = usb_detail::scoreInputAlt(*a);
      if (sc > bestInScore) {
        bestInScore = sc;
        bestIn = a;
      }
    }
    const UsbAudioAltSetting* bestOut = nullptr;
    int32_t bestOutScore = -1;
    for (const auto* a : uac1Outs) {
      if (!usb_detail::altFitsRate(*a, rate)) continue;
      const int32_t sc = usb_detail::scoreOutputAlt(*a);
      if (sc > bestOutScore) {
        bestOutScore = sc;
        bestOut = a;
      }
    }
    if (bestIn != nullptr && bestOut != nullptr &&
        bestIn->interfaceNumber != bestOut->interfaceNumber) {
      plan.valid = true;
      plan.uacVersion = 1;
      plan.sampleRate = rate;
      plan.inputAlt = *bestIn;
      plan.outputAlt = *bestOut;
      return plan;
    }
  }

  plan.errorMessage = "No common sample rate found between UAC1 input and output endpoints";
  return plan;
}

/// Maps requested ToneIOSettings `bufferFrames` (32/64/128/256) to UAC1 Full-Speed
/// ISO packets per URB (1 ms per packet -> 1/2/3/4 ms URB cadence).
/// 64f (default) -> 2 packets/URB (96 frames @ 48kHz, ~8 ms RTL, safe for dual-NAM).
inline int32_t computeDirectUsbPacketsPerUrb(int32_t requestedBufferFrames) {
  if (requestedBufferFrames <= 32) return 1;
  if (requestedBufferFrames <= 64) return 2;
  if (requestedBufferFrames <= 128) return 3;
  return 4;
}

/// Distributes `totalFrames` evenly across `numPackets` ISO packets, clamping
/// each packet to `maxFramesPerPacket`. Returns total frames actually scheduled.
inline int32_t distributeIsoPacketFrames(int32_t totalFrames, int32_t numPackets,
                                         int32_t maxFramesPerPacket,
                                         int32_t* outPacketFrames) {
  if (outPacketFrames == nullptr || numPackets <= 0 || maxFramesPerPacket <= 0) {
    return 0;
  }
  const int32_t safeTotal = std::max<int32_t>(0, totalFrames);
  const int32_t base = safeTotal / numPackets;
  const int32_t rem = safeTotal % numPackets;
  int32_t scheduled = 0;
  for (int32_t i = 0; i < numPackets; ++i) {
    const int32_t want = base + (i < rem ? 1 : 0);
    const int32_t clamped = std::clamp<int32_t>(want, 0, maxFramesPerPacket);
    outPacketFrames[i] = clamped;
    scheduled += clamped;
  }
  return scheduled;
}

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_USB_AUDIO_DESCRIPTORS_H_

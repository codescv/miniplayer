#ifndef MINIPLAYER_AMP_DSP_DIRECT_USB_AUDIO_ENGINE_H_
#define MINIPLAYER_AMP_DSP_DIRECT_USB_AUDIO_ENGINE_H_

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "AmpSignalChain.h"
#include "AndroidAudioEngine.h"
#include "PcmInputConvert.h"
#include "UsbAudioDescriptors.h"

struct APerformanceHintSession;

namespace miniplayer::amp {

/// Experimental Tier-0 userspace USB Audio Class 1.0 (UAC1) full-duplex
/// Isochronous URB engine built directly on Linux `usbdevfs` (`USBDEVFS_SUBMITURB`
/// / `USBDEVFS_REAPURBNDELAY`).
///
/// Bypasses Android AudioFlinger and OEM USB Audio HAL completely using the
/// non-root file descriptor supplied by Android `UsbDeviceConnection.getFileDescriptor()`.
/// Kotlin retains ownership of `UsbDeviceConnection` (and `fd`): callers MUST
/// call `stop()` before releasing interfaces or closing `UsbDeviceConnection`.
class DirectUsbAudioEngine {
 public:
  static constexpr int32_t kMaxDspBlockFrames = AndroidAudioEngine::kMaxDspBlockFrames;
  static constexpr int32_t kNumInUrbs = 4;
  static constexpr int32_t kNumOutUrbs = 4;
  static constexpr int32_t kPrimingOutUrbs = 2;

  explicit DirectUsbAudioEngine(AmpSignalChain* chain);
  ~DirectUsbAudioEngine();

  DirectUsbAudioEngine(const DirectUsbAudioEngine&) = delete;
  DirectUsbAudioEngine& operator=(const DirectUsbAudioEngine&) = delete;

  /// Parses raw USB descriptors, activates UAC1 IN/OUT alternate settings, sets
  /// sample rate, submits initial ISO URBs, and waits briefly for proof-of-life
  /// (first IN URB completion) before returning `running = true`.
  AndroidAudioStatus start(int32_t usbFd, const uint8_t* rawDescriptors,
                           size_t rawDescriptorsLen, int32_t bufferFrames,
                           int32_t preferredSampleRate = 48000);

  /// Stops the RT USB thread, discards and reaps all in-flight URBs, and resets
  /// AudioStreaming interfaces back to alt setting 0. Does NOT close `usbFd`.
  void stop();

  /// Best-effort `USBDEVFS_CONNECT` helper to ask the Linux kernel to re-bind
  /// `snd-usb-audio` on detached interfaces after `UsbDeviceConnection.releaseInterface`.
  static int32_t reconnectKernelDriver(int32_t usbFd, int32_t interfaceNumber);

  /// Parses raw descriptors and returns a human-readable probe summary + plan status.
  static std::string probeDescriptors(const uint8_t* rawDescriptors,
                                      size_t rawDescriptorsLen,
                                      int32_t preferredSampleRate = 48000);

  bool isRunning() const { return running_.load(std::memory_order_acquire); }
  bool isDisconnected() const {
    return disconnected_.load(std::memory_order_acquire);
  }
  AndroidAudioStatus status();
  std::string lastDiagnosticSummary();

  bool prepareChain(double sampleRate, int32_t maxBlockSize);
  void resetChain();
  bool processOffline(const float* inL, const float* inR, float* outL,
                      float* outR, int32_t frames);

 private:
  void stopLocked();
  void ioThreadMain();
  AndroidAudioStatus buildStatusLocked() const;

  AmpSignalChain* chain_;
  mutable std::mutex controlMutex_;
  std::thread ioThread_;

  // Startup proof-of-life barrier between `start()` and `ioThreadMain()`.
  std::mutex startupMutex_;
  std::condition_variable startupCv_;
  bool startupResolved_ = false;
  bool startupOk_ = false;
  int32_t startupErrCode_ = 0;
  std::string startupErrMsg_;

  std::atomic<bool> running_{false};
  std::atomic<bool> stopRequested_{false};
  std::atomic<bool> disconnected_{false};
  std::atomic<bool> pendingReset_{false};
  std::atomic<int32_t> lastErrorCode_{0};
  std::atomic<uint32_t> underruns_{0};
  std::atomic<uint32_t> overruns_{0};
  std::atomic<uint32_t> isoErrors_{0};
  std::atomic<int32_t> outInFlightAtomic_{0};
  std::atomic<uint64_t> inUrbsCompleted_{0};
  std::atomic<uint64_t> outUrbsCompleted_{0};
  std::atomic<bool> adpfActive_{false};

  int32_t usbFd_ = -1;
  DirectUsbFullDuplexPlan plan_;
  int32_t packetsPerUrb_ = 2;
  int32_t inRateSetRc_ = 0;
  int32_t outRateSetRc_ = 0;
  std::string lastErrorMessage_;
  std::string lastDiagSummary_;

  // RT-thread-owned DSP scratch buffers (zero RT allocations).
  alignas(64) float inL_[kMaxDspBlockFrames] = {};
  alignas(64) float inR_[kMaxDspBlockFrames] = {};
  alignas(64) float outL_[kMaxDspBlockFrames] = {};
  alignas(64) float outR_[kMaxDspBlockFrames] = {};
};

}  // namespace miniplayer::amp

#endif  // MINIPLAYER_AMP_DSP_DIRECT_USB_AUDIO_ENGINE_H_

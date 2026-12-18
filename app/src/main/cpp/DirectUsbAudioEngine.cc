#include "DirectUsbAudioEngine.h"

#include <android/log.h>
#include <android/performance_hint.h>
#include <errno.h>
#include <linux/usb/ch9.h>
#include <linux/usbdevice_fs.h>
#include <poll.h>
#include <pthread.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstring>
#include <sstream>

#define USB_AMP_TAG "MiniPlayerDirectUsb"
#define USB_AMP_LOGI(...) __android_log_print(ANDROID_LOG_INFO, USB_AMP_TAG, __VA_ARGS__)
#define USB_AMP_LOGW(...) __android_log_print(ANDROID_LOG_WARN, USB_AMP_TAG, __VA_ARGS__)

namespace miniplayer::amp {
namespace {

inline uint64_t nowNs() {
  return static_cast<uint64_t>(
      std::chrono::duration_cast<std::chrono::nanoseconds>(
          std::chrono::steady_clock::now().time_since_epoch())
          .count());
}

std::string errnoText(int err) {
  const char* s = strerror(err);
  return (s ? std::string(s) : std::string("errno")) + " (" +
         std::to_string(err) + ")";
}

int setInterfaceAlt(int fd, int32_t ifNum, int32_t altSetting) {
  struct usbdevfs_setinterface si {};
  si.interface = static_cast<unsigned int>(ifNum);
  si.altsetting = static_cast<unsigned int>(altSetting);
  if (ioctl(fd, USBDEVFS_SETINTERFACE, &si) != 0) {
    return -errno;
  }
  return 0;
}

int setUac1EndpointSampleRate(int fd, uint8_t epAddress, int32_t sampleRate) {
  uint8_t rateBytes[3] = {
      static_cast<uint8_t>(sampleRate & 0xFF),
      static_cast<uint8_t>((sampleRate >> 8) & 0xFF),
      static_cast<uint8_t>((sampleRate >> 16) & 0xFF),
  };
  struct usbdevfs_ctrltransfer ctrl {};
  ctrl.bRequestType = 0x22;  // Host-to-Device | Class | Endpoint
  ctrl.bRequest = 0x01;      // SET_CUR
  ctrl.wValue = 0x0100;      // SAMPLING_FREQ_CONTROL (0x01) << 8
  ctrl.wIndex = static_cast<uint16_t>(epAddress);
  ctrl.wLength = 3;
  ctrl.timeout = 500;
  ctrl.data = rateBytes;
  if (ioctl(fd, USBDEVFS_CONTROL, &ctrl) < 0) {
    return -errno;
  }
  return 0;
}

constexpr int32_t kMaxPacketsPerUrb = 8;

/// Checks whether a UAC1 endpoint runs at 1 ms ISO packet cadence for the
/// device's negotiated USB bus speed (`USBDEVFS_GET_SPEED`).
/// Full-Speed (1 ms frames): `bInterval == 1`.
/// High-Speed (125 us microframes): `bInterval == 4` (2^(4-1) = 8 uframes = 1 ms).
bool isOneMsIsoCadence(int usbSpeed, uint8_t bInterval) {
  if (usbSpeed == USB_SPEED_FULL) {
    return bInterval == 1;
  }
  if (usbSpeed == USB_SPEED_HIGH) {
    return bInterval == 4;
  }
  // If USBDEVFS_GET_SPEED is unsupported on an older kernel, fall back to bInterval == 1.
  if (usbSpeed <= 0) {
    return bInterval == 1;
  }
  return false;
}

struct IsoUrbSlot {
  static constexpr size_t kUrbRawBytes =
      sizeof(struct usbdevfs_urb) +
      static_cast<size_t>(kMaxPacketsPerUrb) *
          sizeof(struct usbdevfs_iso_packet_desc);

  bool isInput = false;
  int32_t slotIndex = 0;
  bool inFlight = false;
  int32_t numPackets = 0;
  alignas(struct usbdevfs_urb) uint8_t urbRaw[kUrbRawBytes] = {};
  std::vector<uint8_t> dataBuffer;

  struct usbdevfs_urb* urb() {
    return reinterpret_cast<struct usbdevfs_urb*>(urbRaw);
  }

  void allocate(bool input, int32_t idx, int32_t packets, int32_t maxPacketBytes) {
    isInput = input;
    slotIndex = idx;
    inFlight = false;
    numPackets = std::clamp<int32_t>(packets, 1, kMaxPacketsPerUrb);
    std::memset(urbRaw, 0, sizeof(urbRaw));
    dataBuffer.assign(static_cast<size_t>(numPackets) * static_cast<size_t>(maxPacketBytes), 0);
  }

  void prepareInputUrb(uint8_t epAddr, int32_t maxPacketBytes) {
    auto* u = urb();
    std::memset(urbRaw, 0, sizeof(urbRaw));
    u->type = USBDEVFS_URB_TYPE_ISO;
    u->endpoint = epAddr;
    u->flags = USBDEVFS_URB_ISO_ASAP;
    u->buffer = dataBuffer.data();
    u->buffer_length = static_cast<int>(dataBuffer.size());
    u->number_of_packets = numPackets;
    u->usercontext = this;
    for (int32_t i = 0; i < numPackets; ++i) {
      u->iso_frame_desc[i].length = static_cast<unsigned int>(maxPacketBytes);
    }
  }

  void prepareOutputUrb(uint8_t epAddr, const int32_t* packetByteLengths) {
    auto* u = urb();
    std::memset(urbRaw, 0, sizeof(urbRaw));
    u->type = USBDEVFS_URB_TYPE_ISO;
    u->endpoint = epAddr;
    u->flags = USBDEVFS_URB_ISO_ASAP;
    u->buffer = dataBuffer.data();
    u->number_of_packets = numPackets;
    u->usercontext = this;
    int32_t totalBytes = 0;
    for (int32_t i = 0; i < numPackets; ++i) {
      const int32_t len = std::max<int32_t>(0, packetByteLengths[i]);
      u->iso_frame_desc[i].length = static_cast<unsigned int>(len);
      totalBytes += len;
    }
    u->buffer_length = totalBytes;
  }
};

inline bool isFatalUsbStatus(int status) {
  return status == -ENODEV || status == -ESHUTDOWN || status == -ENOENT;
}

}  // namespace

DirectUsbAudioEngine::DirectUsbAudioEngine(AmpSignalChain* chain) : chain_(chain) {}

DirectUsbAudioEngine::~DirectUsbAudioEngine() { stop(); }

int32_t DirectUsbAudioEngine::reconnectKernelDriver(int32_t usbFd,
                                                    int32_t interfaceNumber) {
  if (usbFd < 0 || interfaceNumber < 0) return -EINVAL;
  struct usbdevfs_ioctl cmd {};
  cmd.ifno = interfaceNumber;
  cmd.ioctl_code = USBDEVFS_CONNECT;
  cmd.data = nullptr;
  if (ioctl(usbFd, USBDEVFS_IOCTL, &cmd) < 0) {
    return -errno;
  }
  return 0;
}

std::string DirectUsbAudioEngine::probeDescriptors(const uint8_t* rawDescriptors,
                                                   size_t rawDescriptorsLen,
                                                   int32_t preferredSampleRate) {
  const ParsedUsbAudioDevice parsed =
      parseUsbAudioDescriptors(rawDescriptors, rawDescriptorsLen);
  const DirectUsbFullDuplexPlan plan =
      selectDirectUsbUac1Plan(parsed, preferredSampleRate);
  std::ostringstream oss;
  oss << plan.diagnosticSummary;
  if (plan.valid) {
    oss << " -> selected sr=" << plan.sampleRate
        << " in=if" << plan.inputAlt.interfaceNumber << "/a"
        << plan.inputAlt.alternateSetting << "(" << plan.inputAlt.channels
        << "ch," << plan.inputAlt.bitResolution << "b)"
        << " out=if" << plan.outputAlt.interfaceNumber << "/a"
        << plan.outputAlt.alternateSetting << "(" << plan.outputAlt.channels
        << "ch," << plan.outputAlt.bitResolution << "b)";
  } else {
    oss << " -> unsupported: " << plan.errorMessage;
  }
  return oss.str();
}

AndroidAudioStatus DirectUsbAudioEngine::start(int32_t usbFd,
                                               const uint8_t* rawDescriptors,
                                               size_t rawDescriptorsLen,
                                               int32_t bufferFrames,
                                               int32_t preferredSampleRate) {
  std::lock_guard<std::mutex> lock(controlMutex_);
  stopLocked();

  disconnected_.store(false, std::memory_order_release);
  lastErrorCode_.store(0, std::memory_order_relaxed);
  lastErrorMessage_.clear();
  underruns_.store(0, std::memory_order_relaxed);
  overruns_.store(0, std::memory_order_relaxed);
  isoErrors_.store(0, std::memory_order_relaxed);
  outInFlightAtomic_.store(0, std::memory_order_relaxed);
  inUrbsCompleted_.store(0, std::memory_order_relaxed);
  outUrbsCompleted_.store(0, std::memory_order_relaxed);
  adpfActive_.store(false, std::memory_order_release);
  inRateSetRc_ = 0;
  outRateSetRc_ = 0;

  if (usbFd < 0) {
    lastErrorCode_.store(-EBADF, std::memory_order_relaxed);
    lastErrorMessage_ = "Invalid USB file descriptor";
    return buildStatusLocked();
  }
  if (rawDescriptors == nullptr || rawDescriptorsLen < 18) {
    lastErrorCode_.store(-EINVAL, std::memory_order_relaxed);
    lastErrorMessage_ = "Empty USB raw descriptors";
    return buildStatusLocked();
  }

  const ParsedUsbAudioDevice parsed =
      parseUsbAudioDescriptors(rawDescriptors, rawDescriptorsLen);
  DirectUsbFullDuplexPlan plan =
      selectDirectUsbUac1Plan(parsed, preferredSampleRate);
  lastDiagSummary_ = plan.diagnosticSummary;
  if (!plan.valid) {
    lastErrorCode_.store(-ENOTSUP, std::memory_order_relaxed);
    lastErrorMessage_ = plan.errorMessage;
    USB_AMP_LOGW("Direct USB plan rejected: %s (%s)",
                 plan.errorMessage.c_str(), plan.diagnosticSummary.c_str());
    return buildStatusLocked();
  }

  // Verify 1 ms ISO packet cadence against the negotiated USB bus speed so
  // High-Speed 125 us microframe endpoints are not driven at 8x sample rate.
  int usbSpeed = 0;
#ifdef USBDEVFS_GET_SPEED
  const int speedRc = ioctl(usbFd, USBDEVFS_GET_SPEED, nullptr);
  if (speedRc > 0) usbSpeed = speedRc;
#endif
  if (!isOneMsIsoCadence(usbSpeed, plan.inputAlt.bInterval) ||
      !isOneMsIsoCadence(usbSpeed, plan.outputAlt.bInterval)) {
    lastErrorCode_.store(-ENOTSUP, std::memory_order_relaxed);
    lastErrorMessage_ =
        "Unsupported USB ISO interval (speed=" + std::to_string(usbSpeed) +
        " inInt=" + std::to_string(plan.inputAlt.bInterval) +
        " outInt=" + std::to_string(plan.outputAlt.bInterval) + ")";
    USB_AMP_LOGW("Direct USB rejected: %s", lastErrorMessage_.c_str());
    return buildStatusLocked();
  }

  // Reset alt settings to 0 first to clear any stale kernel ISO reservation.
  (void)setInterfaceAlt(usbFd, plan.inputAlt.interfaceNumber, 0);
  (void)setInterfaceAlt(usbFd, plan.outputAlt.interfaceNumber, 0);

  int rc = setInterfaceAlt(usbFd, plan.inputAlt.interfaceNumber,
                           plan.inputAlt.alternateSetting);
  if (rc < 0) {
    lastErrorCode_.store(rc, std::memory_order_relaxed);
    lastErrorMessage_ = "SETINTERFACE IN(if" +
                        std::to_string(plan.inputAlt.interfaceNumber) + "/a" +
                        std::to_string(plan.inputAlt.alternateSetting) +
                        ") failed: " + errnoText(-rc);
    USB_AMP_LOGW("%s", lastErrorMessage_.c_str());
    return buildStatusLocked();
  }

  rc = setInterfaceAlt(usbFd, plan.outputAlt.interfaceNumber,
                       plan.outputAlt.alternateSetting);
  if (rc < 0) {
    (void)setInterfaceAlt(usbFd, plan.inputAlt.interfaceNumber, 0);
    lastErrorCode_.store(rc, std::memory_order_relaxed);
    lastErrorMessage_ = "SETINTERFACE OUT(if" +
                        std::to_string(plan.outputAlt.interfaceNumber) + "/a" +
                        std::to_string(plan.outputAlt.alternateSetting) +
                        ") failed: " + errnoText(-rc);
    USB_AMP_LOGW("%s", lastErrorMessage_.c_str());
    return buildStatusLocked();
  }

  // Configure UAC1 endpoint sample rates when supported or multi-rate.
  if (plan.outputAlt.supportsSamFreqControl ||
      plan.outputAlt.discreteSampleRates.size() != 1 ||
      plan.outputAlt.continuousRates) {
    outRateSetRc_ = setUac1EndpointSampleRate(usbFd, plan.outputAlt.dataEpAddress,
                                              plan.sampleRate);
  }
  if (plan.inputAlt.supportsSamFreqControl ||
      plan.inputAlt.discreteSampleRates.size() != 1 ||
      plan.inputAlt.continuousRates) {
    inRateSetRc_ = setUac1EndpointSampleRate(usbFd, plan.inputAlt.dataEpAddress,
                                             plan.sampleRate);
  }
  if (outRateSetRc_ == -ENODEV || inRateSetRc_ == -ENODEV) {
    (void)setInterfaceAlt(usbFd, plan.inputAlt.interfaceNumber, 0);
    (void)setInterfaceAlt(usbFd, plan.outputAlt.interfaceNumber, 0);
    lastErrorCode_.store(-ENODEV, std::memory_order_relaxed);
    lastErrorMessage_ = "USB device disconnected during sample-rate setup";
    return buildStatusLocked();
  }

  // Prepare DSP chain before starting RT thread.
  chain_->prepare(static_cast<double>(plan.sampleRate), kMaxDspBlockFrames);

  usbFd_ = usbFd;
  plan_ = plan;
  packetsPerUrb_ = computeDirectUsbPacketsPerUrb(bufferFrames);
  pendingReset_.store(false, std::memory_order_relaxed);
  stopRequested_.store(false, std::memory_order_release);

  {
    std::lock_guard<std::mutex> slock(startupMutex_);
    startupResolved_ = false;
    startupOk_ = false;
    startupErrCode_ = 0;
    startupErrMsg_.clear();
  }

  running_.store(true, std::memory_order_release);
  ioThread_ = std::thread(&DirectUsbAudioEngine::ioThreadMain, this);

  // Proof-of-life handshake: wait up to 350 ms for initial URB submission +
  // first IN URB completion so EACCES/ENOSPC/broken ISO pipes immediately fall
  // back to Tier-1 AAudio instead of running silently.
  bool ok = false;
  int32_t errCode = 0;
  std::string errMsg;
  {
    std::unique_lock<std::mutex> slock(startupMutex_);
    const bool notified = startupCv_.wait_for(
        slock, std::chrono::milliseconds(350),
        [&]() { return startupResolved_; });
    if (notified) {
      ok = startupOk_;
      errCode = startupErrCode_;
      errMsg = startupErrMsg_;
    } else {
      ok = false;
      errCode = -ETIMEDOUT;
      errMsg = "Direct USB ISO startup timed out waiting for first IN URB";
    }
  }

  if (!ok) {
    USB_AMP_LOGW("Direct USB startup failed: %s (inRateRc=%d outRateRc=%d)",
                 errMsg.c_str(), inRateSetRc_, outRateSetRc_);
    stopLocked();
    lastErrorCode_.store(errCode, std::memory_order_relaxed);
    lastErrorMessage_ = errMsg;
    return buildStatusLocked();
  }

  USB_AMP_LOGI(
      "Direct USB started sr=%d pkts/urb=%d in=if%d/a%d(%dch/%db) out=if%d/a%d(%dch/%db) rateRc=(in:%d,out:%d)",
      plan_.sampleRate, packetsPerUrb_, plan_.inputAlt.interfaceNumber,
      plan_.inputAlt.alternateSetting, plan_.inputAlt.channels,
      plan_.inputAlt.bitResolution, plan_.outputAlt.interfaceNumber,
      plan_.outputAlt.alternateSetting, plan_.outputAlt.channels,
      plan_.outputAlt.bitResolution, inRateSetRc_, outRateSetRc_);
  return buildStatusLocked();
}

void DirectUsbAudioEngine::stop() {
  std::lock_guard<std::mutex> lock(controlMutex_);
  stopLocked();
}

void DirectUsbAudioEngine::stopLocked() {
  stopRequested_.store(true, std::memory_order_release);
  if (ioThread_.joinable()) {
    ioThread_.join();
  }
  running_.store(false, std::memory_order_release);
  usbFd_ = -1;
  adpfActive_.store(false, std::memory_order_release);
}

AndroidAudioStatus DirectUsbAudioEngine::status() {
  std::lock_guard<std::mutex> lock(controlMutex_);
  return buildStatusLocked();
}

std::string DirectUsbAudioEngine::lastDiagnosticSummary() {
  std::lock_guard<std::mutex> lock(controlMutex_);
  std::ostringstream oss;
  oss << lastDiagSummary_;
  if (plan_.valid) {
    oss << " rateRc=(in:" << inRateSetRc_ << ",out:" << outRateSetRc_ << ")"
        << " urbs=(in:" << inUrbsCompleted_.load(std::memory_order_relaxed)
        << ",out:" << outUrbsCompleted_.load(std::memory_order_relaxed)
        << ",outQ:" << outInFlightAtomic_.load(std::memory_order_relaxed)
        << ",isoErr:" << isoErrors_.load(std::memory_order_relaxed) << ")";
  }
  if (!lastErrorMessage_.empty()) {
    oss << " err=\"" << lastErrorMessage_ << "\"";
  }
  return oss.str();
}

AndroidAudioStatus DirectUsbAudioEngine::buildStatusLocked() const {
  AndroidAudioStatus s;
  const bool active = running_.load(std::memory_order_acquire) && plan_.valid;
  s.running = active;
  s.liveInput = active;
  s.directUsbActive = active;
  s.directUsbUacVersion = plan_.uacVersion;
  s.directUsbPacketsPerUrb = active ? packetsPerUrb_ : 0;
  s.directUsbIsoErrors =
      static_cast<int32_t>(isoErrors_.load(std::memory_order_relaxed));
  if (active) {
    s.sampleRate = plan_.sampleRate;
    const int32_t framesPerUrb = (plan_.sampleRate * packetsPerUrb_) / 1000;
    s.inputChannels = plan_.inputAlt.channels;
    s.inputBurstFrames = framesPerUrb;
    s.outputBurstFrames = framesPerUrb;
    s.inputBufferFrames = framesPerUrb * kNumInUrbs;
    const int32_t outDepth =
        std::max<int32_t>(1, outInFlightAtomic_.load(std::memory_order_relaxed));
    s.outputBufferFrames = framesPerUrb * outDepth;
    s.inputSharingExclusive = true;
    s.outputSharingExclusive = true;
    s.inputLowLatency = true;
    s.outputLowLatency = true;
    s.inputMMapUsed = false;
    s.outputMMapUsed = false;
    s.mmapQuerySupported = true;
    s.inputFormatActual = static_cast<int32_t>(plan_.inputAlt.pcmFormat());
    s.inputHardwareFormat = s.inputFormatActual;
    s.outputFormatActual = static_cast<int32_t>(plan_.outputAlt.pcmFormat());
    s.outputHardwareFormat = s.outputFormatActual;
    s.adpfActive = adpfActive_.load(std::memory_order_acquire);
    s.ringUnderruns =
        static_cast<int32_t>(underruns_.load(std::memory_order_relaxed));
    s.ringOverruns =
        static_cast<int32_t>(overruns_.load(std::memory_order_relaxed));
    s.inputXRuns = s.directUsbIsoErrors;
    s.outputXRuns = s.ringUnderruns;
    // Honest USB ISO pipeline latency estimate:
    //   input accumulation (packetsPerUrb ms) + output queue depth in flight +
    //   1 ms USB SOF frame quantization.
    s.measuredInputLatencyMs = static_cast<double>(packetsPerUrb_);
    s.measuredOutputLatencyMs =
        static_cast<double>(outDepth) * static_cast<double>(packetsPerUrb_) + 1.0;
    s.estimatedRoundTripLatencyMs =
        s.measuredInputLatencyMs + s.measuredOutputLatencyMs;
  }
  s.errorCode = lastErrorCode_.load(std::memory_order_relaxed);
  s.errorMessage = lastErrorMessage_;
  if (disconnected_.load(std::memory_order_acquire) && s.errorMessage.empty()) {
    s.errorMessage = "Direct USB stream disconnected";
  }
  return s;
}

bool DirectUsbAudioEngine::prepareChain(double sampleRate, int32_t maxBlockSize) {
  std::lock_guard<std::mutex> lock(controlMutex_);
  if (running_.load(std::memory_order_acquire)) return false;
  chain_->prepare(sampleRate, maxBlockSize);
  return true;
}

void DirectUsbAudioEngine::resetChain() {
  std::lock_guard<std::mutex> lock(controlMutex_);
  if (running_.load(std::memory_order_acquire)) {
    pendingReset_.store(true, std::memory_order_release);
  } else {
    chain_->reset();
  }
}

bool DirectUsbAudioEngine::processOffline(const float* inL, const float* inR,
                                          float* outL, float* outR,
                                          int32_t frames) {
  std::lock_guard<std::mutex> lock(controlMutex_);
  if (running_.load(std::memory_order_acquire)) return false;
  chain_->processStereo(inL, inR, outL, outR, frames);
  return true;
}

void DirectUsbAudioEngine::ioThreadMain() {
  pthread_setname_np(pthread_self(), "mp-usb-iso-rt");
  (void)setpriority(PRIO_PROCESS, 0, -19);

  APerformanceHintSession* adpfSession = nullptr;
  const int64_t urbPeriodNs = static_cast<int64_t>(packetsPerUrb_) * 1'000'000LL;
  const int64_t adpfTargetNs =
      std::clamp<int64_t>((urbPeriodNs * 35) / 100, 400'000LL, 1'400'000LL);
  if (__builtin_available(android 33, *)) {
    if (auto* mgr = APerformanceHint_getManager()) {
      const int32_t tid = static_cast<int32_t>(gettid());
      adpfSession = APerformanceHint_createSession(mgr, &tid, 1, adpfTargetNs);
      if (adpfSession != nullptr) {
        adpfActive_.store(true, std::memory_order_release);
      }
    }
  }

  auto resolveStartup = [&](bool ok, int32_t code, const std::string& msg) {
    std::lock_guard<std::mutex> slock(startupMutex_);
    if (!startupResolved_) {
      startupResolved_ = true;
      startupOk_ = ok;
      startupErrCode_ = code;
      startupErrMsg_ = msg;
      startupCv_.notify_all();
    }
  };

  const int fd = usbFd_;
  const int32_t pkts = packetsPerUrb_;
  const int32_t inMaxPkt = plan_.inputAlt.maxPacketSize;
  const int32_t outMaxPkt = plan_.outputAlt.maxPacketSize;
  const int32_t inCh = plan_.inputAlt.channels;
  const int32_t outCh = plan_.outputAlt.channels;
  const int32_t inFrameBytes = inCh * plan_.inputAlt.subframeSize;
  const int32_t outFrameBytes = outCh * plan_.outputAlt.subframeSize;
  const int32_t outMaxFramesPerPkt = std::max<int32_t>(1, outMaxPkt / outFrameBytes);
  const int32_t nominalFramesPerPkt =
      std::clamp<int32_t>(plan_.sampleRate / 1000, 1, outMaxFramesPerPkt);
  const InputSampleFormat inFmt = plan_.inputAlt.pcmFormat();
  const InputSampleFormat outFmt = plan_.outputAlt.pcmFormat();
  const uint8_t inEp = plan_.inputAlt.dataEpAddress;
  const uint8_t outEp = plan_.outputAlt.dataEpAddress;

  std::array<IsoUrbSlot, kNumInUrbs> inSlots;
  std::array<IsoUrbSlot, kNumOutUrbs> outSlots;
  for (int32_t i = 0; i < kNumInUrbs; ++i) {
    inSlots[i].allocate(/*input=*/true, i, pkts, inMaxPkt);
  }
  for (int32_t i = 0; i < kNumOutUrbs; ++i) {
    outSlots[i].allocate(/*input=*/false, i, pkts, outMaxPkt);
  }
  // Aligned packet scratch buffer (allocated once before RT loop) so unaligned
  // packet offsets (`p * inMaxPkt`) never trigger UB/alignment faults on 32-bit ARM.
  std::vector<uint64_t> alignedPktWords(
      (static_cast<size_t>(inMaxPkt) + sizeof(uint64_t) - 1u) / sizeof(uint64_t), 0);
  uint8_t* alignedPktScratch = reinterpret_cast<uint8_t*>(alignedPktWords.data());

  std::array<IsoUrbSlot*, kNumOutUrbs> freeOutStack{};
  int32_t freeOutTop = 0;
  for (int32_t i = kNumOutUrbs - 1; i >= 0; --i) {
    freeOutStack[freeOutTop++] = &outSlots[i];
  }

  int32_t inInFlight = 0;
  int32_t outInFlight = 0;

  auto submitSilentOutUrb = [&]() -> int {
    if (freeOutTop <= 0) return -ENOSPC;
    IsoUrbSlot* slot = freeOutStack[--freeOutTop];
    std::array<int32_t, 8> pktBytes{};
    const int32_t bytesPerPkt = nominalFramesPerPkt * outFrameBytes;
    const int32_t totalBytes = bytesPerPkt * pkts;
    std::memset(slot->dataBuffer.data(), 0, static_cast<size_t>(totalBytes));
    for (int32_t p = 0; p < pkts; ++p) pktBytes[p] = bytesPerPkt;
    slot->prepareOutputUrb(outEp, pktBytes.data());
    if (ioctl(fd, USBDEVFS_SUBMITURB, slot->urb()) < 0) {
      const int err = -errno;
      freeOutStack[freeOutTop++] = slot;
      return err;
    }
    slot->inFlight = true;
    ++outInFlight;
    outInFlightAtomic_.store(outInFlight, std::memory_order_relaxed);
    return 0;
  };

  auto submitInUrb = [&](IsoUrbSlot* slot) -> int {
    slot->prepareInputUrb(inEp, inMaxPkt);
    if (ioctl(fd, USBDEVFS_SUBMITURB, slot->urb()) < 0) {
      return -errno;
    }
    slot->inFlight = true;
    ++inInFlight;
    return 0;
  };

  auto cleanupUrbsAndInterfaces = [&]() {
    for (auto& s : inSlots) {
      if (s.inFlight) (void)ioctl(fd, USBDEVFS_DISCARDURB, s.urb());
    }
    for (auto& s : outSlots) {
      if (s.inFlight) (void)ioctl(fd, USBDEVFS_DISCARDURB, s.urb());
    }
    const uint64_t deadlineNs = nowNs() + 150'000'000ULL;
    while ((inInFlight > 0 || outInFlight > 0) && nowNs() < deadlineNs) {
      struct usbdevfs_urb* reaped = nullptr;
      if (ioctl(fd, USBDEVFS_REAPURBNDELAY, &reaped) == 0 && reaped != nullptr) {
        auto* slot = static_cast<IsoUrbSlot*>(reaped->usercontext);
        if (slot != nullptr && slot->inFlight) {
          slot->inFlight = false;
          if (slot->isInput) {
            --inInFlight;
          } else {
            --outInFlight;
          }
        }
        continue;
      }
      struct pollfd pfd { fd, POLLOUT, 0 };
      const int pr = poll(&pfd, 1, 15);
      if (pr < 0) {
        if (errno == EINTR) continue;
        break;
      }
      if (pr > 0 && (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))) {
        // Reap any already-cancelled URBs once more before giving up on a dead fd.
        while (ioctl(fd, USBDEVFS_REAPURBNDELAY, &reaped) == 0 && reaped != nullptr) {
          auto* slot = static_cast<IsoUrbSlot*>(reaped->usercontext);
          if (slot != nullptr && slot->inFlight) {
            slot->inFlight = false;
            if (slot->isInput) --inInFlight; else --outInFlight;
          }
        }
        break;
      }
    }
    outInFlightAtomic_.store(0, std::memory_order_relaxed);
    (void)setInterfaceAlt(fd, plan_.inputAlt.interfaceNumber, 0);
    (void)setInterfaceAlt(fd, plan_.outputAlt.interfaceNumber, 0);
    if (adpfSession != nullptr) {
      if (__builtin_available(android 33, *)) {
        APerformanceHint_closeSession(adpfSession);
      }
      adpfSession = nullptr;
    }
    adpfActive_.store(false, std::memory_order_release);
  };

  // 1. Prime output queue with silent URBs so the DAC has a clean cushion.
  for (int32_t i = 0; i < kPrimingOutUrbs; ++i) {
    const int rc = submitSilentOutUrb();
    if (rc < 0) {
      cleanupUrbsAndInterfaces();
      resolveStartup(false, rc,
                     "USBDEVFS_SUBMITURB (OUT ISO) failed: " + errnoText(-rc));
      running_.store(false, std::memory_order_release);
      return;
    }
  }

  // 2. Submit all input ISO URBs.
  for (int32_t i = 0; i < kNumInUrbs; ++i) {
    const int rc = submitInUrb(&inSlots[i]);
    if (rc < 0) {
      cleanupUrbsAndInterfaces();
      resolveStartup(false, rc,
                     "USBDEVFS_SUBMITURB (IN ISO) failed: " + errnoText(-rc));
      running_.store(false, std::memory_order_release);
      return;
    }
  }

  // 3. Real-time URB reap/process/resubmit loop.
  uint64_t lastCallbackNs = 0;
  int32_t consecutiveEmptyInUrbs = 0;
  int32_t consecutiveProtoErrors = 0;
  bool verifiedFirstIn = false;

  while (!stopRequested_.load(std::memory_order_acquire)) {
    struct pollfd pfd { fd, POLLOUT, 0 };
    const int pr = poll(&pfd, 1, 50);
    if (pr < 0) {
      if (errno == EINTR) continue;
      const int err = -errno;
      lastErrorCode_.store(err, std::memory_order_relaxed);
      disconnected_.store(true, std::memory_order_release);
      resolveStartup(false, err, "USB poll failed: " + errnoText(-err));
      break;
    }
    if (pr == 0) continue;

    bool fatalDisconnect = false;
    while (true) {
      struct usbdevfs_urb* reaped = nullptr;
      if (ioctl(fd, USBDEVFS_REAPURBNDELAY, &reaped) < 0) {
        if (errno == EAGAIN) break;
        const int err = -errno;
        if (err == -ENODEV || err == -ESHUTDOWN || err == -EBADF) {
          fatalDisconnect = true;
          lastErrorCode_.store(err, std::memory_order_relaxed);
          resolveStartup(false, err, "USB reap failed: " + errnoText(-err));
        }
        break;
      }
      if (reaped == nullptr) break;
      auto* slot = static_cast<IsoUrbSlot*>(reaped->usercontext);
      if (slot == nullptr) continue;

      slot->inFlight = false;
      if (!slot->isInput) {
        --outInFlight;
        outInFlightAtomic_.store(outInFlight, std::memory_order_relaxed);
        outUrbsCompleted_.fetch_add(1, std::memory_order_relaxed);
        if (isFatalUsbStatus(reaped->status)) {
          fatalDisconnect = true;
          lastErrorCode_.store(reaped->status, std::memory_order_relaxed);
          resolveStartup(false, reaped->status,
                         "OUT URB disconnected: " + errnoText(-reaped->status));
          freeOutStack[freeOutTop++] = slot;
          break;
        } else {
          bool hadPktErr = (reaped->status != 0 && reaped->status != -EXDEV);
          for (int32_t p = 0; p < slot->numPackets; ++p) {
            const int ps = static_cast<int>(reaped->iso_frame_desc[p].status);
            if (ps != 0 && ps != -EXDEV) hadPktErr = true;
          }
          if (hadPktErr) isoErrors_.fetch_add(1, std::memory_order_relaxed);
        }
        freeOutStack[freeOutTop++] = slot;
        continue;
      }

      // IN URB completed.
      --inInFlight;
      inUrbsCompleted_.fetch_add(1, std::memory_order_relaxed);

      if (isFatalUsbStatus(reaped->status)) {
        fatalDisconnect = true;
        lastErrorCode_.store(reaped->status, std::memory_order_relaxed);
        resolveStartup(false, reaped->status,
                       "IN URB disconnected: " + errnoText(-reaped->status));
        break;
      }

      int32_t totalFrames = 0;
      bool hadInErr = (reaped->status != 0 && reaped->status != -EXDEV);
      for (int32_t p = 0; p < slot->numPackets; ++p) {
        const auto& desc = reaped->iso_frame_desc[p];
        const int pktStatus = static_cast<int>(desc.status);
        if (pktStatus == -ENODEV || pktStatus == -ESHUTDOWN) {
          fatalDisconnect = true;
          lastErrorCode_.store(pktStatus, std::memory_order_relaxed);
          break;
        }
        if (pktStatus != 0 && pktStatus != -EXDEV) {
          hadInErr = true;
          continue;
        }
        const uint32_t clampedBytes =
            std::min<uint32_t>(desc.actual_length, static_cast<uint32_t>(inMaxPkt));
        const int32_t availFrames =
            static_cast<int32_t>(clampedBytes) / inFrameBytes;
        const int32_t room = kMaxDspBlockFrames - totalFrames;
        const int32_t take = std::min(availFrames, room);
        if (take > 0) {
          const uint8_t* pktPtr =
              slot->dataBuffer.data() +
              static_cast<size_t>(p) * static_cast<size_t>(inMaxPkt);
          const uint8_t* decodeSrc = pktPtr;
          if (inFmt != InputSampleFormat::PcmI24Packed &&
              (reinterpret_cast<uintptr_t>(pktPtr) % 4u) != 0u) {
            std::memcpy(alignedPktScratch, pktPtr,
                        static_cast<size_t>(take) * static_cast<size_t>(inFrameBytes));
            decodeSrc = alignedPktScratch;
          }
          deinterleaveInputToStereoFloat(inFmt, decodeSrc, 0, take, inCh,
                                         inL_ + totalFrames, inR_ + totalFrames);
          totalFrames += take;
        }
      }
      if (fatalDisconnect) {
        resolveStartup(false, lastErrorCode_.load(std::memory_order_relaxed),
                       "IN ISO packet disconnected");
        break;
      }

      if (hadInErr) {
        isoErrors_.fetch_add(1, std::memory_order_relaxed);
        ++consecutiveProtoErrors;
        if (consecutiveProtoErrors >= 32) {
          fatalDisconnect = true;
          lastErrorCode_.store(-EPROTO, std::memory_order_relaxed);
          resolveStartup(false, -EPROTO, "Repeated USB ISO protocol errors");
          break;
        }
      } else {
        consecutiveProtoErrors = 0;
      }

      // Immediately resubmit IN URB to keep the xHCI ring full.
      if (!stopRequested_.load(std::memory_order_acquire)) {
        const int subRc = submitInUrb(slot);
        if (subRc < 0) {
          fatalDisconnect = true;
          lastErrorCode_.store(subRc, std::memory_order_relaxed);
          resolveStartup(false, subRc,
                         "IN URB resubmit failed: " + errnoText(-subRc));
          break;
        }
      }

      if (!verifiedFirstIn) {
        if (totalFrames > 0) {
          verifiedFirstIn = true;
          resolveStartup(true, 0, "");
        } else {
          ++consecutiveEmptyInUrbs;
          if (consecutiveEmptyInUrbs >= 16) {
            resolveStartup(false, -ENODATA,
                           "USB IN ISO URBs returned 0 audio frames");
            fatalDisconnect = true;
            break;
          }
          continue;
        }
      }

      if (totalFrames <= 0 || stopRequested_.load(std::memory_order_acquire)) continue;

      const uint64_t t0 = nowNs();
      const uint64_t gapNs = lastCallbackNs ? (t0 - lastCallbackNs) : 0;
      lastCallbackNs = t0;

      if (pendingReset_.exchange(false, std::memory_order_acq_rel)) {
        chain_->reset();
      }

      chain_->processStereo(inL_, inR_, outL_, outR_, totalFrames);

      const uint64_t renderNs = nowNs() - t0;
      if (adpfSession != nullptr) {
        if (__builtin_available(android 33, *)) {
          APerformanceHint_reportActualWorkDuration(
              adpfSession, std::max<int64_t>(1, static_cast<int64_t>(renderNs)));
        }
      }
      chain_->recordRenderCallbackTiming(totalFrames, renderNs, /*pullNs=*/0,
                                         /*pullStatus=*/0, gapNs);

      // Re-cushion OUT queue if it drained completely.
      if (outInFlight == 0) {
        underruns_.fetch_add(1, std::memory_order_relaxed);
        if (freeOutTop >= 2) {
          (void)submitSilentOutUrb();
        }
      }

      if (freeOutTop <= 0) {
        overruns_.fetch_add(1, std::memory_order_relaxed);
        continue;
      }

      IsoUrbSlot* outSlot = freeOutStack[--freeOutTop];
      std::array<int32_t, 8> pktFrames{};
      std::array<int32_t, 8> pktBytes{};
      const int32_t scheduledFrames = distributeIsoPacketFrames(
          totalFrames, pkts, outMaxFramesPerPkt, pktFrames.data());
      int32_t frameCursor = 0;
      size_t byteCursor = 0;
      for (int32_t p = 0; p < pkts; ++p) {
        const int32_t pf = pktFrames[p];
        pktBytes[p] = pf * outFrameBytes;
        if (pf > 0) {
          interleaveStereoFloatToOutput(outFmt, outL_ + frameCursor,
                                        outR_ + frameCursor, pf, outCh,
                                        outSlot->dataBuffer.data() + byteCursor,
                                        0);
          frameCursor += pf;
          byteCursor += static_cast<size_t>(pktBytes[p]);
        }
      }
      (void)scheduledFrames;
      outSlot->prepareOutputUrb(outEp, pktBytes.data());
      if (ioctl(fd, USBDEVFS_SUBMITURB, outSlot->urb()) < 0) {
        const int err = -errno;
        freeOutStack[freeOutTop++] = outSlot;
        if (err == -ENODEV || err == -ESHUTDOWN) {
          fatalDisconnect = true;
          lastErrorCode_.store(err, std::memory_order_relaxed);
          break;
        }
        isoErrors_.fetch_add(1, std::memory_order_relaxed);
      } else {
        outSlot->inFlight = true;
        ++outInFlight;
        outInFlightAtomic_.store(outInFlight, std::memory_order_relaxed);
      }
    }

    if (fatalDisconnect || (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))) {
      disconnected_.store(true, std::memory_order_release);
      break;
    }
  }

  cleanupUrbsAndInterfaces();
  resolveStartup(false, -ECANCELED, "Direct USB stopped during startup");
  running_.store(false, std::memory_order_release);
}

}  // namespace miniplayer::amp

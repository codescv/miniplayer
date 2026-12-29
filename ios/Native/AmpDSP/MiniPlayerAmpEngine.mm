#import "MiniPlayerAmpEngine.h"

#include <mach/mach_time.h>
#include <algorithm>
#include <atomic>
#include <cstddef>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "AmpSignalChain.h"
#include "NamModelEngine.h"

using miniplayer::amp::AmpChainParams;
using miniplayer::amp::AmpMetersSnapshot;
using miniplayer::amp::AmpRenderTelemetrySnapshot;
using miniplayer::amp::AmpSignalChain;
using miniplayer::amp::AuditionSource;
using miniplayer::amp::DriveMode;
using miniplayer::amp::InputChannelMode;
using miniplayer::amp::IrCabinetConvolver;
using miniplayer::amp::NamMetadata;
using miniplayer::amp::NamModel;
using miniplayer::amp::TunerReading;

static NSString *const kMiniPlayerAmpErrorDomain = @"com.miniplayer.app.amp";

static NSError *MakeAmpError(NSInteger code, const std::string &msg) {
  NSString *desc = [NSString stringWithUTF8String:msg.c_str()] ?: @"DSP error";
  return [NSError errorWithDomain:kMiniPlayerAmpErrorDomain
                             code:code
                         userInfo:@{NSLocalizedDescriptionKey : desc}];
}

static MiniPlayerNamModelInfo *MakeNamInfo(const NamMetadata &meta) {
  MiniPlayerNamModelInfo *info = [[MiniPlayerNamModelInfo alloc] init];
  info.architecture = [NSString stringWithUTF8String:meta.architecture.c_str()] ?: @"";
  info.version = [NSString stringWithUTF8String:meta.version.c_str()] ?: @"";
  info.sampleRate = meta.sampleRate;
  info.hasInputLevelDbu = meta.hasInputLevelDbu;
  info.inputLevelDbu = meta.inputLevelDbu;
  info.isSlimmable = meta.isSlimmable;
  NSMutableArray<NSNumber *> *ch = [NSMutableArray arrayWithCapacity:meta.allowedChannels.size()];
  for (int c : meta.allowedChannels) [ch addObject:@(c)];
  info.allowedChannels = ch;
  info.weightCount = meta.weightCount;
  return info;
}

@implementation MiniPlayerAmpParameters

- (instancetype)init {
  if ((self = [super init])) {
    AmpChainParams d;
    _monitorEnabled = d.monitorEnabled;
    _tunerMute = d.tunerMute;
    _inputChannel = static_cast<MiniPlayerInputChannelMode>(d.inputChannel);
    _interfaceDbu = d.interfaceDbu;
    _calibrateToModel = d.calibrateToModel;
    _inputGainDb = d.inputGainDb;
    _masterGainLinear = d.masterGainLinear;
    _auditionSource = static_cast<MiniPlayerAuditionSource>(d.auditionSource);
    _recordDI = d.recordDI;

    _gateEnabled = d.gateEnabled;
    _gateThresholdDb = d.gateThresholdDb;
    _gateReleaseMs = d.gateReleaseMs;

    _driveEnabled = d.driveEnabled;
    _driveMode = static_cast<MiniPlayerDriveMode>(d.driveMode);
    _driveAmount = d.driveAmount;
    _driveTone = d.driveTone;
    _driveLevelDb = d.driveLevelDb;
    _pedalNamInputDb = d.pedalNamInputDb;
    _pedalNamMix = d.pedalNamMix;
    _pedalNamTone = d.pedalNamTone;

    _ampEnabled = d.ampEnabled;
    _ampInputTrimDb = d.ampInputTrimDb;
    _ampOutputDb = d.ampOutputDb;
    _ampSlimRatio = d.ampSlimRatio;

    _cabEnabled = d.cabEnabled;
    _cabHpfHz = d.cabHpfHz;
    _cabLpfHz = d.cabLpfHz;
    _cabSteepLpf = d.cabSteepLpf;
    _cabLevelDb = d.cabLevelDb;

    _eqEnabled = d.eqEnabled;
    _eqBassDb = d.eqBassDb;
    _eqMidDb = d.eqMidDb;
    _eqTrebleDb = d.eqTrebleDb;
    _eqPresenceDb = d.eqPresenceDb;
    _compEnabled = d.compEnabled;
    _compThresholdDb = d.compThresholdDb;
    _compRatio = d.compRatio;

    _spaceEnabled = d.spaceEnabled;
    _delayEnabled = d.delayEnabled;
    _delayPingPong = d.delayPingPong;
    _delayTimeMs = d.delayTimeMs;
    _delayFeedback = d.delayFeedback;
    _delayToneHz = d.delayToneHz;
    _delayMix = d.delayMix;
    _reverbEnabled = d.reverbEnabled;
    _reverbDecay = d.reverbDecay;
    _reverbDamping = d.reverbDamping;
    _reverbMix = d.reverbMix;
    _sectionLevelOffsetDb = d.sectionLevelOffsetDb;
    _sectionPan = d.sectionPan;
  }
  return self;
}

- (id)copyWithZone:(NSZone *)zone {
  MiniPlayerAmpParameters *c = [[[self class] allocWithZone:zone] init];
  c.monitorEnabled = _monitorEnabled;
  c.tunerMute = _tunerMute;
  c.inputChannel = _inputChannel;
  c.interfaceDbu = _interfaceDbu;
  c.calibrateToModel = _calibrateToModel;
  c.inputGainDb = _inputGainDb;
  c.masterGainLinear = _masterGainLinear;
  c.auditionSource = _auditionSource;
  c.recordDI = _recordDI;
  c.gateEnabled = _gateEnabled;
  c.gateThresholdDb = _gateThresholdDb;
  c.gateReleaseMs = _gateReleaseMs;
  c.driveEnabled = _driveEnabled;
  c.driveMode = _driveMode;
  c.driveAmount = _driveAmount;
  c.driveTone = _driveTone;
  c.driveLevelDb = _driveLevelDb;
  c.pedalNamInputDb = _pedalNamInputDb;
  c.pedalNamMix = _pedalNamMix;
  c.pedalNamTone = _pedalNamTone;
  c.ampEnabled = _ampEnabled;
  c.ampInputTrimDb = _ampInputTrimDb;
  c.ampOutputDb = _ampOutputDb;
  c.ampSlimRatio = _ampSlimRatio;
  c.cabEnabled = _cabEnabled;
  c.cabHpfHz = _cabHpfHz;
  c.cabLpfHz = _cabLpfHz;
  c.cabSteepLpf = _cabSteepLpf;
  c.cabLevelDb = _cabLevelDb;
  c.eqEnabled = _eqEnabled;
  c.eqBassDb = _eqBassDb;
  c.eqMidDb = _eqMidDb;
  c.eqTrebleDb = _eqTrebleDb;
  c.eqPresenceDb = _eqPresenceDb;
  c.compEnabled = _compEnabled;
  c.compThresholdDb = _compThresholdDb;
  c.compRatio = _compRatio;
  c.spaceEnabled = _spaceEnabled;
  c.delayEnabled = _delayEnabled;
  c.delayPingPong = _delayPingPong;
  c.delayTimeMs = _delayTimeMs;
  c.delayFeedback = _delayFeedback;
  c.delayToneHz = _delayToneHz;
  c.delayMix = _delayMix;
  c.reverbEnabled = _reverbEnabled;
  c.reverbDecay = _reverbDecay;
  c.reverbDamping = _reverbDamping;
  c.reverbMix = _reverbMix;
  c.sectionLevelOffsetDb = _sectionLevelOffsetDb;
  c.sectionPan = _sectionPan;
  return c;
}

@end

@implementation MiniPlayerNamModelInfo
@end

@implementation MiniPlayerAmpMeters
@end

@implementation MiniPlayerTunerReading
@end

@implementation MiniPlayerAmpRenderTelemetry
@end

static MiniPlayerAmpRenderTelemetry *MakeRenderTelemetry(const AmpRenderTelemetrySnapshot &s) {
  MiniPlayerAmpRenderTelemetry *t = [[MiniPlayerAmpRenderTelemetry alloc] init];
  t.callbackCount = s.callbackCount;
  t.minFrames = s.minFrames;
  t.maxFrames = s.maxFrames;
  t.lastFrames = s.lastFrames;
  t.renderTotalNs = s.renderTotalNs;
  t.renderMaxNs = s.renderMaxNs;
  t.pullTotalNs = s.pullTotalNs;
  t.pullMaxNs = s.pullMaxNs;
  t.processMaxNs = s.processMaxNs;
  t.pedalNamMaxNs = s.pedalNamMaxNs;
  t.ampNamMaxNs = s.ampNamMaxNs;
  t.cabIrMaxNs = s.cabIrMaxNs;
  t.maxCallbackGapNs = s.maxCallbackGapNs;
  t.overrunCount = s.overrunCount;
  t.nearOverrunCount = s.nearOverrunCount;
  t.lateGapCount = s.lateGapCount;
  t.pullErrorCount = s.pullErrorCount;
  t.lastPullStatus = s.lastPullStatus;
  t.xfadeCallbacks = s.xfadeCallbacks;
  t.sampleRate = s.sampleRate;
  t.ampLoaded = s.ampLoaded;
  t.pedalLoaded = s.pedalLoaded;
  t.cabLoaded = s.cabLoaded;
  t.ampResampling = s.ampResampling;
  t.pedalResampling = s.pedalResampling;
  t.irTailPartitions = s.irTailPartitions;
  t.dspOptimized = s.dspOptimized;
  t.lifetimeCallbacks = s.lifetimeCallbacks;
  t.lifetimeOverruns = s.lifetimeOverruns;
  t.lifetimeLateGaps = s.lifetimeLateGaps;
  t.lifetimePullErrors = s.lifetimePullErrors;
  t.lifetimeMaxRenderNs = s.lifetimeMaxRenderNs;
  t.lifetimeMaxGapNs = s.lifetimeMaxGapNs;
  return t;
}

static inline uint64_t TicksToNs(uint64_t ticks, uint32_t numer, uint32_t denom) {
  return static_cast<uint64_t>((static_cast<unsigned __int128>(ticks) * numer) / denom);
}

// MARK: - MiniPlayerGuitarAudioUnit (In-Process CoreAudio AUAudioUnit)

namespace {

constexpr int32_t kMaxRenderFrames = 4096;
constexpr UInt32 kMaxInputChannels = 32;

/// Stable heap-allocated render state owned by `MiniPlayerGuitarAudioUnit`.
/// Preallocated for up to 4096 frames x 32 non-interleaved input channels (supports multi-channel
/// USB interfaces such as Audient iD14 MKII with 10 inputs) so `internalRenderBlock` captures only
/// this stable raw pointer with zero reallocations, zero ARC, and zero use-after-free across
/// `allocateRenderResources` / `deallocateRenderResources` cycles.
struct GuitarRenderState {
  std::atomic<AmpSignalChain *> chain{nullptr};
  std::atomic<int32_t> maxFrames{kMaxRenderFrames};
  std::atomic<UInt32> inputChannels{2};
  std::atomic<bool> inputInterleaved{false};
  std::atomic<uint64_t> prevCallbackStartTicks{0};
  uint32_t timebaseNumer = 1;
  uint32_t timebaseDenom = 1;

  std::vector<float> pullChannelScratch;
  std::vector<float> deinterleavedL;
  std::vector<float> deinterleavedR;
  std::vector<float> outScratchL;
  std::vector<float> outScratchR;
  std::vector<uint8_t> pullAblStorage;

  GuitarRenderState() {
    mach_timebase_info_data_t tb{};
    if (mach_timebase_info(&tb) == KERN_SUCCESS && tb.denom != 0) {
      timebaseNumer = tb.numer;
      timebaseDenom = tb.denom;
    }
    pullChannelScratch.assign(static_cast<size_t>(kMaxInputChannels) * kMaxRenderFrames, 0.0f);
    deinterleavedL.assign(kMaxRenderFrames, 0.0f);
    deinterleavedR.assign(kMaxRenderFrames, 0.0f);
    outScratchL.assign(kMaxRenderFrames, 0.0f);
    outScratchR.assign(kMaxRenderFrames, 0.0f);
    const size_t ablBytes =
        offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer) * kMaxInputChannels;
    pullAblStorage.assign(ablBytes, 0);
  }
};

}  // namespace

@interface MiniPlayerGuitarAudioUnit () {
  AUAudioUnitBus *_inputBus;
  AUAudioUnitBus *_outputBus;
  AUAudioUnitBusArray *_inputBusArray;
  AUAudioUnitBusArray *_outputBusArray;
  std::shared_ptr<AmpSignalChain> _chain;
  std::unique_ptr<GuitarRenderState> _renderState;
}
- (void)bindSignalChain:(std::shared_ptr<AmpSignalChain>)chain;
@end

@implementation MiniPlayerGuitarAudioUnit

- (instancetype)initWithComponentDescription:(AudioComponentDescription)componentDescription
                                     options:(AudioComponentInstantiationOptions)options
                                       error:(NSError *_Nullable *)outError {
  if ((self = [super initWithComponentDescription:componentDescription
                                          options:options
                                            error:outError])) {
    _renderState = std::make_unique<GuitarRenderState>();
    AVAudioFormat *defaultFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000.0
                                                                                  channels:2];
    _inputBus = [[AUAudioUnitBus alloc] initWithFormat:defaultFormat error:outError];
    _outputBus = [[AUAudioUnitBus alloc] initWithFormat:defaultFormat error:outError];
    if (!_inputBus || !_outputBus) return nil;
    // Allow multi-channel class-compliant USB interfaces (e.g., Audient iD14 10-in).
    _inputBus.maximumChannelCount = kMaxInputChannels;
    _outputBus.maximumChannelCount = 2;
    _inputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self
                                                            busType:AUAudioUnitBusTypeInput
                                                             busses:@[ _inputBus ]];
    _outputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self
                                                             busType:AUAudioUnitBusTypeOutput
                                                              busses:@[ _outputBus ]];
    self.maximumFramesToRender = kMaxRenderFrames;
  }
  return self;
}

- (void)bindSignalChain:(std::shared_ptr<AmpSignalChain>)chain {
  _chain = std::move(chain);
  if (_renderState) {
    _renderState->chain.store(_chain.get(), std::memory_order_release);
  }
}

- (AUAudioUnitBusArray *)inputBusses {
  return _inputBusArray;
}

- (AUAudioUnitBusArray *)outputBusses {
  return _outputBusArray;
}

- (BOOL)allocateRenderResourcesAndReturnError:(NSError *_Nullable *)outError {
  // Update RenderState BEFORE calling `[super allocateRenderResourcesAndReturnError:]`, because
  // `AUAudioUnitV2Bridge` may cache `internalRenderBlock` during the super call.
  const int32_t clampedFrames = static_cast<int32_t>(std::min<AUAudioFrameCount>(
      kMaxRenderFrames, std::max<AUAudioFrameCount>(256, self.maximumFramesToRender)));
  const UInt32 clampedInCh =
      std::min<UInt32>(kMaxInputChannels, std::max<UInt32>(1, _inputBus.format.channelCount));
  _renderState->maxFrames.store(clampedFrames, std::memory_order_release);
  _renderState->inputChannels.store(clampedInCh, std::memory_order_release);
  _renderState->inputInterleaved.store(_inputBus.format.isInterleaved, std::memory_order_release);
  _renderState->prevCallbackStartTicks.store(0, std::memory_order_release);
  if (_chain) {
    const double sr =
        _outputBus.format.sampleRate > 1000.0 ? _outputBus.format.sampleRate : 48000.0;
    if (std::fabs(_chain->sampleRate() - sr) > 1.0) {
      _chain->prepare(sr, kMaxRenderFrames);
    }
    _renderState->chain.store(_chain.get(), std::memory_order_release);
  }
  return [super allocateRenderResourcesAndReturnError:outError];
}

- (void)deallocateRenderResources {
  if (_renderState) {
    _renderState->prevCallbackStartTicks.store(0, std::memory_order_release);
  }
  [super deallocateRenderResources];
}

- (AUInternalRenderBlock)internalRenderBlock {
  // Capture ONLY the stable heap-allocated RenderState pointer (valid for AU's full lifetime).
  // Strictly zero ARC, zero malloc, zero ObjC calls, zero locks on the real-time audio thread.
  GuitarRenderState *state = _renderState.get();

  return ^AUAudioUnitStatus(
      AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timestamp,
      AUAudioFrameCount frameCount, NSInteger outputBusNumber, AudioBufferList *outputData,
      const AURenderEvent *realtimeEventListHead, AURenderPullInputBlock pullInputBlock) {
    (void)outputBusNumber;
    (void)realtimeEventListHead;
    if (!outputData || outputData->mNumberBuffers == 0) return kAudioUnitErr_InvalidParameter;

    const int32_t frames = static_cast<int32_t>(frameCount);
    if (!state || frames <= 0 || frames > kMaxRenderFrames) {
      for (UInt32 b = 0; b < outputData->mNumberBuffers; ++b) {
        if (outputData->mBuffers[b].mData) {
          std::memset(outputData->mBuffers[b].mData, 0, outputData->mBuffers[b].mDataByteSize);
        }
      }
      return noErr;
    }

    const uint64_t renderStartTicks = mach_absolute_time();
    const uint64_t prevTicks =
        state->prevCallbackStartTicks.exchange(renderStartTicks, std::memory_order_relaxed);
    const uint64_t gapNs =
        (prevTicks > 0 && renderStartTicks > prevTicks)
            ? TicksToNs(renderStartTicks - prevTicks, state->timebaseNumer, state->timebaseDenom)
            : 0;
    uint64_t pullNs = 0;
    int32_t pullStatus = 0;

    const float *srcL = nullptr;
    const float *srcR = nullptr;

    if (pullInputBlock) {
      const UInt32 inCh = state->inputChannels.load(std::memory_order_acquire);
      const bool interleaved = state->inputInterleaved.load(std::memory_order_acquire);
      auto *pullAbl = reinterpret_cast<AudioBufferList *>(state->pullAblStorage.data());

      if (interleaved) {
        pullAbl->mNumberBuffers = 1;
        pullAbl->mBuffers[0].mNumberChannels = inCh;
        pullAbl->mBuffers[0].mDataByteSize = static_cast<UInt32>(frames * inCh * sizeof(float));
        pullAbl->mBuffers[0].mData = state->pullChannelScratch.data();
      } else {
        pullAbl->mNumberBuffers = inCh;
        for (UInt32 c = 0; c < inCh; ++c) {
          pullAbl->mBuffers[c].mNumberChannels = 1;
          pullAbl->mBuffers[c].mDataByteSize = static_cast<UInt32>(frames * sizeof(float));
          pullAbl->mBuffers[c].mData =
              state->pullChannelScratch.data() + static_cast<size_t>(c) * kMaxRenderFrames;
        }
      }

      AudioUnitRenderActionFlags pullFlags = 0;
      const uint64_t pullStartTicks = mach_absolute_time();
      AUAudioUnitStatus status = pullInputBlock(&pullFlags, timestamp, frameCount, 0, pullAbl);
      const uint64_t pullEndTicks = mach_absolute_time();
      pullNs =
          (pullEndTicks > pullStartTicks)
              ? TicksToNs(pullEndTicks - pullStartTicks, state->timebaseNumer, state->timebaseDenom)
              : 0;
      pullStatus = static_cast<int32_t>(status);
      if (status == noErr) {
        if (interleaved) {
          const float *interData = static_cast<const float *>(pullAbl->mBuffers[0].mData);
          if (interData && inCh >= 1) {
            float *dL = state->deinterleavedL.data();
            float *dR = state->deinterleavedR.data();
            for (int32_t i = 0; i < frames; ++i) {
              dL[i] = interData[i * inCh];
              dR[i] = (inCh >= 2) ? interData[i * inCh + 1] : dL[i];
            }
            srcL = dL;
            srcR = dR;
          }
        } else {
          srcL = static_cast<const float *>(pullAbl->mBuffers[0].mData);
          srcR = (inCh >= 2) ? static_cast<const float *>(pullAbl->mBuffers[1].mData) : srcL;
        }
      }
    }

    float *outLBuf = state->outScratchL.data();
    float *outRBuf = state->outScratchR.data();
    AmpSignalChain *chainPtr = state->chain.load(std::memory_order_acquire);
    if (chainPtr) {
      chainPtr->processStereo(srcL, srcR, outLBuf, outRBuf, frames);
    } else {
      std::memset(outLBuf, 0, sizeof(float) * frames);
      std::memset(outRBuf, 0, sizeof(float) * frames);
    }

    // Copy processed stereo output to CoreAudio output buffer list (handles non-interleaved or
    // mono).
    if (outputData->mNumberBuffers >= 2) {
      if (outputData->mBuffers[0].mData) {
        std::memcpy(outputData->mBuffers[0].mData, outLBuf, sizeof(float) * frames);
      }
      if (outputData->mBuffers[1].mData) {
        std::memcpy(outputData->mBuffers[1].mData, outRBuf, sizeof(float) * frames);
      }
    } else if (outputData->mNumberBuffers == 1 && outputData->mBuffers[0].mData) {
      float *dst = static_cast<float *>(outputData->mBuffers[0].mData);
      if (outputData->mBuffers[0].mNumberChannels >= 2) {
        for (int32_t i = 0; i < frames; ++i) {
          dst[2 * i] = outLBuf[i];
          dst[2 * i + 1] = outRBuf[i];
        }
      } else {
        for (int32_t i = 0; i < frames; ++i) {
          dst[i] = 0.5f * (outLBuf[i] + outRBuf[i]);
        }
      }
    }
    if (chainPtr) {
      const uint64_t renderEndTicks = mach_absolute_time();
      const uint64_t renderNs = (renderEndTicks > renderStartTicks)
                                    ? TicksToNs(renderEndTicks - renderStartTicks,
                                                state->timebaseNumer, state->timebaseDenom)
                                    : 0;
      chainPtr->recordRenderCallbackTiming(frames, renderNs, pullNs, pullStatus, gapNs);
    }
    if (actionFlags) *actionFlags &= ~kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
  };
}

@end

// MARK: - MiniPlayerAmpEngine

@implementation MiniPlayerAmpEngine {
  std::shared_ptr<AmpSignalChain> _chain;
}

- (instancetype)initWithSampleRate:(double)sampleRate maxBlockSize:(int32_t)maxBlockSize {
  if ((self = [super init])) {
    _chain = std::make_shared<AmpSignalChain>(sampleRate, maxBlockSize);
  }
  return self;
}

+ (AudioComponentDescription)audioUnitComponentDescription {
  AudioComponentDescription desc{};
  desc.componentType = kAudioUnitType_Effect;
  desc.componentSubType = 0x6e416d70;       // 'nAmp'
  desc.componentManufacturer = 0x506c6179;  // 'Play'
  desc.componentFlags = 0;
  desc.componentFlagsMask = 0;
  return desc;
}

+ (void)registerAudioUnitIfNeeded {
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    [AUAudioUnit registerSubclass:[MiniPlayerGuitarAudioUnit class]
           asComponentDescription:[self audioUnitComponentDescription]
                             name:@"Play: NAM Guitar Amp"
                          version:1];
  });
}

- (BOOL)attachToAudioUnit:(AVAudioUnit *)audioUnit {
  if (![audioUnit.AUAudioUnit isKindOfClass:[MiniPlayerGuitarAudioUnit class]]) return NO;
  MiniPlayerGuitarAudioUnit *guitarAU = (MiniPlayerGuitarAudioUnit *)audioUnit.AUAudioUnit;
  [guitarAU bindSignalChain:_chain];
  return YES;
}

- (AVAudioSourceNodeRenderBlock)makeOfflineAuditionRenderBlock {
  std::shared_ptr<AmpSignalChain> chain = _chain;
  auto prevTicks = std::make_shared<std::atomic<uint64_t>>(0);
  mach_timebase_info_data_t tb{};
  uint32_t numer = 1;
  uint32_t denom = 1;
  if (mach_timebase_info(&tb) == KERN_SUCCESS && tb.denom != 0) {
    numer = tb.numer;
    denom = tb.denom;
  }
  return ^OSStatus(BOOL *isSilence, const AudioTimeStamp *timestamp, AVAudioFrameCount frameCount,
                   AudioBufferList *outputData) {
    (void)isSilence;
    (void)timestamp;
    if (!outputData || outputData->mNumberBuffers == 0) return noErr;
    const int32_t frames = static_cast<int32_t>(frameCount);
    if (frames <= 0 || !chain || outputData->mNumberBuffers < 2 || !outputData->mBuffers[0].mData ||
        !outputData->mBuffers[1].mData) {
      for (UInt32 b = 0; b < outputData->mNumberBuffers; ++b) {
        if (outputData->mBuffers[b].mData) {
          std::memset(outputData->mBuffers[b].mData, 0, outputData->mBuffers[b].mDataByteSize);
        }
      }
      return noErr;
    }
    const uint64_t startTicks = mach_absolute_time();
    const uint64_t lastTicks = prevTicks->exchange(startTicks, std::memory_order_relaxed);
    const uint64_t gapNs = (lastTicks > 0 && startTicks > lastTicks)
                               ? TicksToNs(startTicks - lastTicks, numer, denom)
                               : 0;
    auto *outL = static_cast<float *>(outputData->mBuffers[0].mData);
    auto *outR = static_cast<float *>(outputData->mBuffers[1].mData);
    chain->processStereo(nullptr, nullptr, outL, outR, frames);
    const uint64_t endTicks = mach_absolute_time();
    const uint64_t renderNs =
        (endTicks > startTicks) ? TicksToNs(endTicks - startTicks, numer, denom) : 0;
    chain->recordRenderCallbackTiming(frames, renderNs, 0, 0, gapNs);
    return noErr;
  };
}

- (void)prepareWithSampleRate:(double)sampleRate maxBlockSize:(int32_t)maxBlockSize {
  _chain->prepare(sampleRate, maxBlockSize);
}

- (void)reset {
  _chain->reset();
}

- (void)updateParameters:(MiniPlayerAmpParameters *)p {
  AmpChainParams c;
  c.monitorEnabled = p.monitorEnabled;
  c.tunerMute = p.tunerMute;
  c.inputChannel = static_cast<InputChannelMode>(p.inputChannel);
  c.interfaceDbu = p.interfaceDbu;
  c.calibrateToModel = p.calibrateToModel;
  c.inputGainDb = p.inputGainDb;
  c.masterGainLinear = p.masterGainLinear;
  c.auditionSource = static_cast<AuditionSource>(p.auditionSource);
  c.recordDI = p.recordDI;

  c.gateEnabled = p.gateEnabled;
  c.gateThresholdDb = p.gateThresholdDb;
  c.gateReleaseMs = p.gateReleaseMs;

  c.driveEnabled = p.driveEnabled;
  c.driveMode = static_cast<DriveMode>(p.driveMode);
  c.driveAmount = p.driveAmount;
  c.driveTone = p.driveTone;
  c.driveLevelDb = p.driveLevelDb;
  c.pedalNamInputDb = p.pedalNamInputDb;
  c.pedalNamMix = p.pedalNamMix;
  c.pedalNamTone = p.pedalNamTone;

  c.ampEnabled = p.ampEnabled;
  c.ampInputTrimDb = p.ampInputTrimDb;
  c.ampOutputDb = p.ampOutputDb;
  c.ampSlimRatio = p.ampSlimRatio;

  c.cabEnabled = p.cabEnabled;
  c.cabHpfHz = p.cabHpfHz;
  c.cabLpfHz = p.cabLpfHz;
  c.cabSteepLpf = p.cabSteepLpf;
  c.cabLevelDb = p.cabLevelDb;

  c.eqEnabled = p.eqEnabled;
  c.eqBassDb = p.eqBassDb;
  c.eqMidDb = p.eqMidDb;
  c.eqTrebleDb = p.eqTrebleDb;
  c.eqPresenceDb = p.eqPresenceDb;
  c.compEnabled = p.compEnabled;
  c.compThresholdDb = p.compThresholdDb;
  c.compRatio = p.compRatio;

  c.spaceEnabled = p.spaceEnabled;
  c.delayEnabled = p.delayEnabled;
  c.delayPingPong = p.delayPingPong;
  c.delayTimeMs = p.delayTimeMs;
  c.delayFeedback = p.delayFeedback;
  c.delayToneHz = p.delayToneHz;
  c.delayMix = p.delayMix;
  c.reverbEnabled = p.reverbEnabled;
  c.reverbDecay = p.reverbDecay;
  c.reverbDamping = p.reverbDamping;
  c.reverbMix = p.reverbMix;
  c.sectionLevelOffsetDb = p.sectionLevelOffsetDb;
  c.sectionPan = p.sectionPan;

  _chain->updateParams(c);
}

- (nullable MiniPlayerNamModelInfo *)loadAmpNamAtPath:(NSString *)path error:(NSError **)error {
  return [self loadAmpNamAtPath:path stageCompensationDb:0.0f error:error];
}

- (nullable MiniPlayerNamModelInfo *)loadAmpNamAtPath:(NSString *)path
                                  stageCompensationDb:(float)stageCompensationDb
                                                error:(NSError **)error {
  NamMetadata meta;
  std::string err;
  if (!_chain->loadAmpNamFile(std::string(path.UTF8String ?: ""), &meta, &err,
                              stageCompensationDb)) {
    if (error) *error = MakeAmpError(1, err);
    return nil;
  }
  return MakeNamInfo(meta);
}

- (nullable MiniPlayerNamModelInfo *)loadAmpNamJson:(NSString *)jsonText error:(NSError **)error {
  NamMetadata meta;
  std::string err;
  if (!_chain->loadAmpNamJson(std::string(jsonText.UTF8String ?: ""), &meta, &err)) {
    if (error) *error = MakeAmpError(1, err);
    return nil;
  }
  return MakeNamInfo(meta);
}

- (void)clearAmpNam {
  _chain->clearAmpNam();
}

- (nullable MiniPlayerNamModelInfo *)loadPedalNamAtPath:(NSString *)path error:(NSError **)error {
  return [self loadPedalNamAtPath:path stageCompensationDb:0.0f error:error];
}

- (nullable MiniPlayerNamModelInfo *)loadPedalNamAtPath:(NSString *)path
                                    stageCompensationDb:(float)stageCompensationDb
                                                  error:(NSError **)error {
  NamMetadata meta;
  std::string err;
  if (!_chain->loadPedalNamFile(std::string(path.UTF8String ?: ""), &meta, &err,
                                stageCompensationDb)) {
    if (error) *error = MakeAmpError(2, err);
    return nil;
  }
  return MakeNamInfo(meta);
}

- (nullable MiniPlayerNamModelInfo *)loadPedalNamJson:(NSString *)jsonText error:(NSError **)error {
  NamMetadata meta;
  std::string err;
  if (!_chain->loadPedalNamJson(std::string(jsonText.UTF8String ?: ""), &meta, &err)) {
    if (error) *error = MakeAmpError(2, err);
    return nil;
  }
  return MakeNamInfo(meta);
}

- (void)clearPedalNam {
  _chain->clearPedalNam();
}

- (BOOL)loadCabIrAtPath:(NSString *)path error:(NSError **)error {
  std::string err;
  if (!_chain->loadCabIrFile(std::string(path.UTF8String ?: ""), &err)) {
    if (error) *error = MakeAmpError(3, err);
    return NO;
  }
  return YES;
}

- (BOOL)loadCabIrSamples:(const float *)samples count:(NSInteger)count {
  if (!samples || count <= 0) return NO;
  std::vector<float> vec(samples, samples + count);
  return _chain->loadCabIrSamples(vec);
}

- (void)clearCabIr {
  _chain->clearCabIr();
}

- (BOOL)loadAuditionSampleForSource:(MiniPlayerAuditionSource)source
                             atPath:(NSString *)path
                              error:(NSError **)error {
  std::string err;
  if (!_chain->loadAuditionSampleFile(static_cast<AuditionSource>(source),
                                      std::string(path.UTF8String ?: ""), &err)) {
    if (error) *error = MakeAmpError(4, err);
    return NO;
  }
  return YES;
}

- (void)clearSpaceTails {
  _chain->clearSpaceTails();
}

- (void)collectGarbage {
  _chain->collectGarbage();
}

- (void)clearRecordedDI {
  _chain->clearRecordedDI();
}

- (MiniPlayerAmpMeters *)readMetersAndResetClip:(BOOL)resetClip {
  AmpMetersSnapshot s = _chain->readMeters(resetClip);
  MiniPlayerAmpMeters *m = [[MiniPlayerAmpMeters alloc] init];
  m.inputPeakLinear = s.inputPeakLinear;
  m.inputRmsLinear = s.inputRmsLinear;
  m.inputClipped = s.inputClipped;
  m.outputPeakLinear = s.outputPeakLinear;
  m.outputRmsLinear = s.outputRmsLinear;
  m.limiterActive = s.limiterActive;
  m.recordedDISeconds = s.recordedDISeconds;
  m.isRecordingDI = s.isRecordingDI;
  return m;
}

- (MiniPlayerTunerReading *)computeTunerReading {
  TunerReading r = _chain->computeTunerReading();
  MiniPlayerTunerReading *out = [[MiniPlayerTunerReading alloc] init];
  out.valid = r.valid;
  out.frequencyHz = r.frequencyHz;
  out.midiNote = r.midiNote;
  out.centsOffset = r.centsOffset;
  out.confidence = r.confidence;
  return out;
}

- (MiniPlayerAmpRenderTelemetry *)drainRenderTelemetry {
  return MakeRenderTelemetry(_chain->drainRenderTelemetry());
}

- (MiniPlayerAmpRenderTelemetry *)peekRenderTelemetry {
  return MakeRenderTelemetry(_chain->peekRenderTelemetry());
}

- (void)resetRenderTelemetry {
  _chain->resetRenderTelemetry();
}

- (void)processOfflineInputLeft:(nullable const float *)inL
                     inputRight:(nullable const float *)inR
                     outputLeft:(float *)outL
                    outputRight:(float *)outR
                     frameCount:(int32_t)frameCount {
  mach_timebase_info_data_t tb{};
  uint32_t numer = 1;
  uint32_t denom = 1;
  if (mach_timebase_info(&tb) == KERN_SUCCESS && tb.denom != 0) {
    numer = tb.numer;
    denom = tb.denom;
  }
  const uint64_t t0 = mach_absolute_time();
  _chain->processStereo(inL, inR, outL, outR, frameCount);
  const uint64_t t1 = mach_absolute_time();
  const uint64_t renderNs = (t1 > t0) ? TicksToNs(t1 - t0, numer, denom) : 0;
  _chain->recordRenderCallbackTiming(frameCount, renderNs, 0, 0, 0);
}

+ (BOOL)runStandaloneNamJson:(NSString *)jsonText
                       input:(const float *)input
                      output:(float *)output
                  frameCount:(int32_t)frameCount
                       error:(NSError **)error {
  std::string err;
  auto model = NamModel::loadFromJson(std::string(jsonText.UTF8String ?: ""), 512, &err);
  if (!model) {
    if (error) *error = MakeAmpError(10, err);
    return NO;
  }
  model->process(input, output, frameCount);
  return YES;
}

+ (BOOL)runStandaloneConvolverImpulse:(const float *)impulse
                        impulseLength:(int32_t)impulseLength
                                input:(const float *)input
                               output:(float *)output
                           frameCount:(int32_t)frameCount {
  if (!impulse || impulseLength <= 0 || !input || !output || frameCount <= 0) return NO;
  IrCabinetConvolver conv;
  std::vector<float> ir(impulse, impulse + impulseLength);
  if (!conv.loadImpulse(ir)) return NO;
  conv.process(input, output, frameCount);
  return YES;
}

@end

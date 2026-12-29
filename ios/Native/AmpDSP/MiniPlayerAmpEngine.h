// Objective-C++ bridge and real-time in-process AUAudioUnit for MiniPlayer's
// C++20 NAM guitar amp modeling + zero-latency IR cabinet DSP chain.

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MiniPlayerInputChannelMode) {
  MiniPlayerInputChannelModeChannel1 NS_SWIFT_NAME(channel1) = 0,
      MiniPlayerInputChannelModeChannel2 NS_SWIFT_NAME(channel2) = 1, MiniPlayerInputChannelModeStereoSum NS_SWIFT_NAME(stereoSum) = 2,
      };

typedef NS_ENUM(NSInteger, MiniPlayerDriveMode) {
  MiniPlayerDriveModeBuiltInTS808 NS_SWIFT_NAME(builtInTS808) = 0,
      MiniPlayerDriveModeBuiltInCleanBoost NS_SWIFT_NAME(builtInCleanBoost) = 1,
          MiniPlayerDriveModePedalNam NS_SWIFT_NAME(pedalNam) = 2,
              MiniPlayerDriveModeBuiltInBD2 NS_SWIFT_NAME(builtInBD2) = 3, MiniPlayerDriveModeBuiltInRAT NS_SWIFT_NAME(builtInRAT) = 4,
              };

typedef NS_ENUM(NSInteger, MiniPlayerAuditionSource) {
  MiniPlayerAuditionSourceLiveInput NS_SWIFT_NAME(liveInput) = 0,
      MiniPlayerAuditionSourceBuiltInJRock NS_SWIFT_NAME(builtInJRock) = 1,
          MiniPlayerAuditionSourceBuiltInBlues NS_SWIFT_NAME(builtInBlues) = 2,
              MiniPlayerAuditionSourceBuiltInClean NS_SWIFT_NAME(builtInClean) = 3,
                  MiniPlayerAuditionSourceRecordedDI NS_SWIFT_NAME(recordedDI) = 4,
                      MiniPlayerAuditionSourceBuiltInLead NS_SWIFT_NAME(builtInLead) = 5,
                  };

/// Plain value snapshot of all real-time DSP parameters sent from Swift UI to the C++ audio chain.
@interface MiniPlayerAmpParameters : NSObject <NSCopying>
@property(nonatomic) BOOL monitorEnabled;
@property(nonatomic) BOOL tunerMute;
@property(nonatomic) MiniPlayerInputChannelMode inputChannel;
@property(nonatomic) float interfaceDbu;
@property(nonatomic) BOOL calibrateToModel;
@property(nonatomic) float inputGainDb;
@property(nonatomic) float masterGainLinear;
@property(nonatomic) MiniPlayerAuditionSource auditionSource;
@property(nonatomic) BOOL recordDI;

@property(nonatomic) BOOL gateEnabled;
@property(nonatomic) float gateThresholdDb;
@property(nonatomic) float gateReleaseMs;

@property(nonatomic) BOOL driveEnabled;
@property(nonatomic) MiniPlayerDriveMode driveMode;
@property(nonatomic) float driveAmount;
@property(nonatomic) float driveTone;
@property(nonatomic) float driveLevelDb;
@property(nonatomic) float pedalNamInputDb;
@property(nonatomic) float pedalNamMix;
@property(nonatomic) float pedalNamTone;

@property(nonatomic) BOOL ampEnabled;
@property(nonatomic) float ampInputTrimDb;
@property(nonatomic) float ampOutputDb;
@property(nonatomic) float ampSlimRatio;

@property(nonatomic) BOOL cabEnabled;
@property(nonatomic) float cabHpfHz;
@property(nonatomic) float cabLpfHz;
@property(nonatomic) BOOL cabSteepLpf;
@property(nonatomic) float cabLevelDb;

@property(nonatomic) BOOL eqEnabled;
@property(nonatomic) float eqBassDb;
@property(nonatomic) float eqMidDb;
@property(nonatomic) float eqTrebleDb;
@property(nonatomic) float eqPresenceDb;
@property(nonatomic) BOOL compEnabled;
@property(nonatomic) float compThresholdDb;
@property(nonatomic) float compRatio;

@property(nonatomic) BOOL spaceEnabled;
@property(nonatomic) BOOL delayEnabled;
@property(nonatomic) BOOL delayPingPong;
@property(nonatomic) float delayTimeMs;
@property(nonatomic) float delayFeedback;
@property(nonatomic) float delayToneHz;
@property(nonatomic) float delayMix;
@property(nonatomic) BOOL reverbEnabled;
@property(nonatomic) float reverbDecay;
@property(nonatomic) float reverbDamping;
@property(nonatomic) float reverbMix;

@property(nonatomic) float sectionLevelOffsetDb;
@property(nonatomic) float sectionPan;
@end

@interface MiniPlayerNamModelInfo : NSObject
@property(nonatomic, copy) NSString *architecture;
@property(nonatomic, copy) NSString *version;
@property(nonatomic) double sampleRate;
@property(nonatomic) BOOL hasInputLevelDbu;
@property(nonatomic) double inputLevelDbu;
@property(nonatomic) BOOL isSlimmable;
@property(nonatomic, copy) NSArray<NSNumber *> *allowedChannels;
@property(nonatomic) NSInteger weightCount;
@end

@interface MiniPlayerAmpMeters : NSObject
@property(nonatomic) float inputPeakLinear;
@property(nonatomic) float inputRmsLinear;
@property(nonatomic) BOOL inputClipped;
@property(nonatomic) float outputPeakLinear;
@property(nonatomic) float outputRmsLinear;
@property(nonatomic) BOOL limiterActive;
@property(nonatomic) float recordedDISeconds;
@property(nonatomic) BOOL isRecordingDI;
@end

@interface MiniPlayerTunerReading : NSObject
@property(nonatomic) BOOL valid;
@property(nonatomic) float frequencyHz;
@property(nonatomic) NSInteger midiNote;
@property(nonatomic) float centsOffset;
@property(nonatomic) float confidence;
@end

/// Windowed and cumulative real-time render telemetry from the C++20/CoreAudio DSP pipeline.
@interface MiniPlayerAmpRenderTelemetry : NSObject
@property(nonatomic) uint64_t callbackCount;
@property(nonatomic) int32_t minFrames;
@property(nonatomic) int32_t maxFrames;
@property(nonatomic) int32_t lastFrames;
@property(nonatomic) uint64_t renderTotalNs;
@property(nonatomic) uint64_t renderMaxNs;
@property(nonatomic) uint64_t pullTotalNs;
@property(nonatomic) uint64_t pullMaxNs;
@property(nonatomic) uint64_t processMaxNs;
@property(nonatomic) uint64_t pedalNamMaxNs;
@property(nonatomic) uint64_t ampNamMaxNs;
@property(nonatomic) uint64_t cabIrMaxNs;
@property(nonatomic) uint64_t maxCallbackGapNs;
@property(nonatomic) uint32_t overrunCount;
@property(nonatomic) uint32_t nearOverrunCount;
@property(nonatomic) uint32_t lateGapCount;
@property(nonatomic) uint32_t pullErrorCount;
@property(nonatomic) int32_t lastPullStatus;
@property(nonatomic) uint32_t xfadeCallbacks;
@property(nonatomic) double sampleRate;
@property(nonatomic) BOOL ampLoaded;
@property(nonatomic) BOOL pedalLoaded;
@property(nonatomic) BOOL cabLoaded;
@property(nonatomic) BOOL ampResampling;
@property(nonatomic) BOOL pedalResampling;
@property(nonatomic) int32_t irTailPartitions;
@property(nonatomic) BOOL dspOptimized;
@property(nonatomic) uint64_t lifetimeCallbacks;
@property(nonatomic) uint64_t lifetimeOverruns;
@property(nonatomic) uint64_t lifetimeLateGaps;
@property(nonatomic) uint64_t lifetimePullErrors;
@property(nonatomic) uint64_t lifetimeMaxRenderNs;
@property(nonatomic) uint64_t lifetimeMaxGapNs;
@end

/// Owns the C++20 `AmpSignalChain` and binds it to an in-process `AUAudioUnit` for zero-latency
/// insertion into `AVAudioEngine`.
@interface MiniPlayerAmpEngine : NSObject

- (instancetype)initWithSampleRate:(double)sampleRate maxBlockSize:(int32_t)maxBlockSize;

/// Registers the in-process `MiniPlayerGuitarAudioUnit` component (idempotent).
+ (AudioComponentDescription)audioUnitComponentDescription;
+ (void)registerAudioUnitIfNeeded;

/// Binds this engine's C++ DSP chain to an instantiated `AVAudioUnit`.
- (BOOL)attachToAudioUnit:(AVAudioUnit *)audioUnit;

/// Returns a real-time safe `AVAudioSourceNodeRenderBlock` for offline DI auditioning
/// (captures only C++ state; zero ObjC dispatch, ARC, or locks on the CoreAudio render thread).
- (AVAudioSourceNodeRenderBlock)makeOfflineAuditionRenderBlock;

- (void)prepareWithSampleRate:(double)sampleRate maxBlockSize:(int32_t)maxBlockSize;
- (void)reset;
- (void)updateParameters:(MiniPlayerAmpParameters *)parameters NS_SWIFT_NAME(updateParameters(_:));

- (nullable MiniPlayerNamModelInfo *)loadAmpNamAtPath:(NSString *)path
                                                error:(NSError *_Nullable *_Nullable)error;
- (nullable MiniPlayerNamModelInfo *)loadAmpNamAtPath:(NSString *)path
                                  stageCompensationDb:(float)stageCompensationDb
                                                error:(NSError *_Nullable *_Nullable)error;
- (nullable MiniPlayerNamModelInfo *)loadAmpNamJson:(NSString *)jsonText
                                              error:(NSError *_Nullable *_Nullable)error;
- (void)clearAmpNam;

- (nullable MiniPlayerNamModelInfo *)loadPedalNamAtPath:(NSString *)path
                                                  error:(NSError *_Nullable *_Nullable)error;
- (nullable MiniPlayerNamModelInfo *)loadPedalNamAtPath:(NSString *)path
                                    stageCompensationDb:(float)stageCompensationDb
                                                  error:(NSError *_Nullable *_Nullable)error;
- (nullable MiniPlayerNamModelInfo *)loadPedalNamJson:(NSString *)jsonText
                                                error:(NSError *_Nullable *_Nullable)error;
- (void)clearPedalNam;

- (BOOL)loadCabIrAtPath:(NSString *)path error:(NSError *_Nullable *_Nullable)error;
- (BOOL)loadCabIrSamples:(const float *)samples count:(NSInteger)count;
- (void)clearCabIr;

- (BOOL)loadAuditionSampleForSource:(MiniPlayerAuditionSource)source
                             atPath:(NSString *)path
                              error:(NSError *_Nullable *_Nullable)error;
- (void)clearSpaceTails;

- (void)collectGarbage;
- (void)clearRecordedDI;

- (MiniPlayerAmpMeters *)readMetersAndResetClip:(BOOL)resetClip;
- (MiniPlayerTunerReading *)computeTunerReading;
- (MiniPlayerAmpRenderTelemetry *)drainRenderTelemetry;
- (MiniPlayerAmpRenderTelemetry *)peekRenderTelemetry;
- (void)resetRenderTelemetry;

/// Deterministic offline render for unit tests (same C++ pipeline as real-time AU).
- (void)processOfflineInputLeft:(nullable const float *)inL
                     inputRight:(nullable const float *)inR
                     outputLeft:(float *)outL
                    outputRight:(float *)outR
                     frameCount:(int32_t)frameCount;

/// Standalone NAM-only offline helper for direct mathematical parity tests.
+ (BOOL)runStandaloneNamJson:(NSString *)jsonText
                       input:(const float *)input
                      output:(float *)output
                  frameCount:(int32_t)frameCount
                       error:(NSError *_Nullable *_Nullable)error;

/// Standalone IR convolver offline helper for direct mathematical identity tests.
+ (BOOL)runStandaloneConvolverImpulse:(const float *)impulse
                        impulseLength:(int32_t)impulseLength
                                input:(const float *)input
                               output:(float *)output
                           frameCount:(int32_t)frameCount;

@end

/// In-process CoreAudio `AUAudioUnit` effect hosting `AmpSignalChain` directly on the IO thread.
@interface MiniPlayerGuitarAudioUnit : AUAudioUnit
@end

NS_ASSUME_NONNULL_END

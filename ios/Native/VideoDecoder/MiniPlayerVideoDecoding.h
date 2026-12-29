// Shared types for MiniPlayer's hybrid video decoders (VideoToolbox hardware
// + libvpx / dav1d software), all producing NV12 `CVPixelBuffer`s ready for
// `AVSampleBufferDisplayLayer`.

#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MiniPlayerVideoCodec) {
  MiniPlayerVideoCodecVP8 NS_SWIFT_NAME(vp8) = 0,
      MiniPlayerVideoCodecVP9 NS_SWIFT_NAME(vp9) = 1,
                                            MiniPlayerVideoCodecAV1 NS_SWIFT_NAME(av1) = 2,
      };

typedef NS_ENUM(NSInteger, MiniPlayerDecodeStatus) {
  /// A displayable frame was produced and returned.
  MiniPlayerDecodeStatusFrame = 0,
  /// The sample was consumed without a returned frame (hidden / altref frame,
  /// or output suppressed with `outputFrame:NO`).
  MiniPlayerDecodeStatusNoFrame = 1,
  /// Corrupt data or decoder failure.
  MiniPlayerDecodeStatusError = 2,
  /// The VideoToolbox session was invalidated (e.g. app backgrounded):
  /// recreate it and resume decoding from a keyframe.
  MiniPlayerDecodeStatusSessionInvalid = 3,
};

/// Stream description used to build decoders.
@interface MiniPlayerVideoFormat : NSObject
@property(nonatomic) MiniPlayerVideoCodec codec;
@property(nonatomic) int32_t width;
@property(nonatomic) int32_t height;
@property(nonatomic) int32_t bitDepth;
@property(nonatomic) BOOL fullRange;
/// ISO/IEC 23091-4 code points (1 = BT.709, 9 = BT.2020, 16 = PQ, 18 = HLG...).
@property(nonatomic) int32_t colorPrimaries;
@property(nonatomic) int32_t transferCharacteristics;
@property(nonatomic) int32_t matrixCoefficients;
/// 12-byte version-1 `vpcC` FullBox payload (VP9 / VP8).
@property(nonatomic, copy, nullable) NSData *vpcCPayload;
/// Raw `av1C` payload (AV1).
@property(nonatomic, copy, nullable) NSData *av1CPayload;
@end

/// One decoder instance; not thread-safe (drive it from one serial queue).
@protocol MiniPlayerVideoDecoding <NSObject>
@property(nonatomic, readonly, getter=isHardwareAccelerated) BOOL hardwareAccelerated;

/// Decodes one compressed MP4 sample (VP9 superframe / AV1 temporal unit) and
/// returns the shown frame as a +1 NV12 pixel buffer, or NULL (see `status`).
- (nullable CVPixelBufferRef)decodeSample:(NSData *)sample
                              outputFrame:(BOOL)outputFrame
                                   status:(MiniPlayerDecodeStatus *)status CF_RETURNS_RETAINED
    NS_SWIFT_NAME(decode(sample:outputFrame:status:));

/// Drops reference state; the next sample must be a keyframe.
- (void)flush;
@end

/// Attaches colour primaries / transfer / YCbCr matrix to `pixelBuffer`.
FOUNDATION_EXTERN void MiniPlayerAttachColorInfo(CVPixelBufferRef pixelBuffer,
                                                 MiniPlayerVideoFormat *format);

/// NV12 pixel format matching `fullRange`.
FOUNDATION_EXTERN OSType MiniPlayerNV12PixelFormat(BOOL fullRange);

/// ISO/IEC 23091-4 code point → CoreVideo / CoreMedia colour constants.
FOUNDATION_EXTERN CFStringRef MiniPlayerPrimariesForCode(int32_t code);
FOUNDATION_EXTERN CFStringRef MiniPlayerTransferForCode(int32_t code);
FOUNDATION_EXTERN CFStringRef MiniPlayerMatrixForCode(int32_t code, int32_t height);

NS_ASSUME_NONNULL_END

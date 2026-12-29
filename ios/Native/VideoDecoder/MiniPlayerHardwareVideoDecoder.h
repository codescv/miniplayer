// VideoToolbox hardware decoder for VP9 / AV1 in MP4, outputting NV12.
//
// The `CMVideoFormatDescription` mirrors Hamplayer's
// `HAMFormatDescriptionExtensionsForVisualSampleEntry`: `Depth = 24`,
// `FullRangeVideo`, `BitsPerComponent`, colour primaries / transfer / matrix
// and the `vpcC` (12-byte FullBox) or `av1C` atom under
// `SampleDescriptionExtensionAtoms`.

#import "MiniPlayerVideoDecoding.h"

NS_ASSUME_NONNULL_BEGIN

@interface MiniPlayerHardwareVideoDecoder : NSObject <MiniPlayerVideoDecoding>

/// Registers Apple's supplemental VP9 decoder (iOS 26.2+), once per process.
+ (void)registerSupplementalDecoders;

/// `VTIsHardwareDecodeSupported` for the codec (after registration). VP8 is
/// never hardware decoded.
+ (BOOL)isHardwareDecodeSupportedForCodec:(MiniPlayerVideoCodec)codec;

- (nullable instancetype)initWithFormat:(MiniPlayerVideoFormat *)format NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Tears down and recreates the `VTDecompressionSession` (after
/// `kVTInvalidSessionErr` / returning to the foreground). The caller must
/// resume from a keyframe.
- (BOOL)recreateSession;

/// Last VideoToolbox status (diagnostics).
@property(nonatomic, readonly) OSStatus lastStatus;

@end

NS_ASSUME_NONNULL_END

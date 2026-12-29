// Software VP8 / VP9 (libvpx) and AV1 (dav1d) decoder producing NV12
// `CVPixelBuffer`s from a recycled `CVPixelBufferPool` (no per-frame
// allocations once the pool is warm). Used whenever VideoToolbox cannot
// decode the stream (Simulator, AV1 before A17 Pro / M3, VP8, unusual VP9
// profiles) or fails mid-stream.

#import "MiniPlayerVideoDecoding.h"

NS_ASSUME_NONNULL_BEGIN

@interface MiniPlayerSoftwareVideoDecoder : NSObject <MiniPlayerVideoDecoding>

/// VP8, VP9 (8-bit; 10/12-bit when libvpx is built high-bitdepth) and AV1
/// (8/10/12-bit) are supported.
+ (BOOL)supportsCodec:(MiniPlayerVideoCodec)codec;

/// `threads` <= 0 picks a default from the active core count.
- (nullable instancetype)initWithFormat:(MiniPlayerVideoFormat *)format
                                threads:(int)threads NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Frames (shown pictures) decoded since creation, including suppressed ones.
@property(nonatomic, readonly) NSInteger decodedPictureCount;

@end

NS_ASSUME_NONNULL_END

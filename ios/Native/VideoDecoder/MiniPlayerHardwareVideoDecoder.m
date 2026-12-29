#import "MiniPlayerHardwareVideoDecoder.h"

#import <CoreMedia/CoreMedia.h>
#import <VideoToolbox/VideoToolbox.h>

static CMVideoCodecType MPCodecType(MiniPlayerVideoCodec codec) {
  switch (codec) {
    case MiniPlayerVideoCodecVP8:
      return 'vp08';
    case MiniPlayerVideoCodecVP9:
      return kCMVideoCodecType_VP9;
    case MiniPlayerVideoCodecAV1:
      return kCMVideoCodecType_AV1;
  }
  return 0;
}

@implementation MiniPlayerHardwareVideoDecoder {
  MiniPlayerVideoFormat *_format;
  CMVideoFormatDescriptionRef _formatDescription;
  VTDecompressionSessionRef _session;
}

+ (void)registerSupplementalDecoders {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
#if defined(__IPHONE_26_2) && (__IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_26_2)
    if (@available(iOS 26.2, *)) {
      VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9);
    }
#endif
  });
}

+ (BOOL)isHardwareDecodeSupportedForCodec:(MiniPlayerVideoCodec)codec {
  if (codec == MiniPlayerVideoCodecVP8) return NO;
  [self registerSupplementalDecoders];
  static BOOL supportsVP9;
  static BOOL supportsAV1;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    supportsVP9 = VTIsHardwareDecodeSupported(kCMVideoCodecType_VP9);
    supportsAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1);
  });
  return codec == MiniPlayerVideoCodecVP9 ? supportsVP9 : supportsAV1;
}

- (nullable instancetype)initWithFormat:(MiniPlayerVideoFormat *)format {
  self = [super init];
  if (!self) return nil;
  if (format.codec == MiniPlayerVideoCodecVP8 || format.width <= 0 || format.height <= 0) {
    return nil;
  }
  [[self class] registerSupplementalDecoders];
  _format = format;
  if (![self createFormatDescription] || ![self createSession]) return nil;
  return self;
}

- (void)dealloc {
  [self destroySession];
  if (_formatDescription) CFRelease(_formatDescription);
}

- (BOOL)isHardwareAccelerated {
  return YES;
}

- (BOOL)createFormatDescription {
  NSMutableDictionary<NSString *, id> *extensions = [NSMutableDictionary dictionary];
  NSMutableDictionary<NSString *, id> *atoms = [NSMutableDictionary dictionary];
  extensions[(__bridge NSString *)kCMFormatDescriptionExtension_FormatName] =
      _format.codec == MiniPlayerVideoCodecAV1 ? @"av01" : @"vp09";
  // 24 means YUV. See http://developer.apple.com/qa/qa2001/qa1183.html
  extensions[(__bridge NSString *)kCMFormatDescriptionExtension_Depth] = @24;
  extensions[(__bridge NSString *)kCMFormatDescriptionExtension_FullRangeVideo] =
      @(_format.fullRange);
  extensions[(__bridge NSString *)kCMFormatDescriptionExtension_BitsPerComponent] =
      @(MAX(8, _format.bitDepth));
  extensions[(__bridge NSString *)kCMFormatDescriptionExtension_ColorPrimaries] =
      (__bridge NSString *)MiniPlayerPrimariesForCode(_format.colorPrimaries);
  extensions[(__bridge NSString *)kCMFormatDescriptionExtension_TransferFunction] =
      (__bridge NSString *)MiniPlayerTransferForCode(_format.transferCharacteristics);
  extensions[(__bridge NSString *)kCMFormatDescriptionExtension_YCbCrMatrix] =
      (__bridge NSString *)MiniPlayerMatrixForCode(_format.matrixCoefficients, _format.height);
  if (_format.codec == MiniPlayerVideoCodecVP9 && _format.vpcCPayload.length == 12) {
    atoms[@"vpcC"] = _format.vpcCPayload;
  }
  if (_format.codec == MiniPlayerVideoCodecAV1 && _format.av1CPayload.length >= 4) {
    atoms[@"av1C"] = _format.av1CPayload;
  }
  if (atoms.count > 0) {
    extensions[(__bridge NSString *)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] =
        atoms;
  }
  OSStatus status = CMVideoFormatDescriptionCreate(
      kCFAllocatorDefault, MPCodecType(_format.codec), _format.width, _format.height,
      (__bridge CFDictionaryRef)extensions, &_formatDescription);
  _lastStatus = status;
  return status == noErr && _formatDescription != NULL;
}

- (BOOL)createSession {
  NSDictionary *destination = @{
    (id)kCVPixelBufferPixelFormatTypeKey : @(MiniPlayerNV12PixelFormat(_format.fullRange)),
    (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    (id)kCVPixelBufferMetalCompatibilityKey : @YES,
  };
  OSStatus status =
      VTDecompressionSessionCreate(kCFAllocatorDefault, _formatDescription, NULL,
                                   (__bridge CFDictionaryRef)destination, NULL, &_session);
  _lastStatus = status;
  if (status != noErr || !_session) {
    _session = NULL;
    return NO;
  }
  VTSessionSetProperty(_session, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);
  return YES;
}

- (void)destroySession {
  if (!_session) return;
  VTDecompressionSessionWaitForAsynchronousFrames(_session);
  VTDecompressionSessionInvalidate(_session);
  CFRelease(_session);
  _session = NULL;
}

- (BOOL)recreateSession {
  [self destroySession];
  return [self createSession];
}

- (void)flush {
  if (_session) VTDecompressionSessionWaitForAsynchronousFrames(_session);
}

- (nullable CVPixelBufferRef)decodeSample:(NSData *)sample
                              outputFrame:(BOOL)outputFrame
                                   status:(MiniPlayerDecodeStatus *)status {
  *status = MiniPlayerDecodeStatusError;
  if (!_session) {
    *status = MiniPlayerDecodeStatusSessionInvalid;
    return NULL;
  }
  const size_t length = sample.length;
  if (length == 0) return NULL;

  CMBlockBufferRef block = NULL;
  OSStatus err = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, length,
                                                    kCFAllocatorDefault, NULL, 0, length,
                                                    kCMBlockBufferAssureMemoryNowFlag, &block);
  if (err != noErr || !block) return NULL;
  err = CMBlockBufferReplaceDataBytes(sample.bytes, block, 0, length);
  CMSampleBufferRef sampleBuffer = NULL;
  if (err == noErr) {
    const size_t sizes[1] = {length};
    err = CMSampleBufferCreateReady(kCFAllocatorDefault, block, _formatDescription, 1, 0, NULL, 1,
                                    sizes, &sampleBuffer);
  }
  CFRelease(block);
  if (err != noErr || !sampleBuffer) return NULL;

  __block CVPixelBufferRef output = NULL;
  __block OSStatus callbackStatus = noErr;
  __block BOOL dropped = NO;
  VTDecodeInfoFlags infoFlags = 0;
  const VTDecodeFrameFlags flags = outputFrame ? 0 : kVTDecodeFrame_DoNotOutputFrame;
  err = VTDecompressionSessionDecodeFrameWithOutputHandler(
      _session, sampleBuffer, flags, &infoFlags,
      ^(OSStatus st, VTDecodeInfoFlags info, CVImageBufferRef image, CMTime pts, CMTime dur) {
        if (st != noErr) {
          callbackStatus = st;
          return;
        }
        if (image) {
          if (output) CVPixelBufferRelease(output);
          output = CVPixelBufferRetain(image);
          dropped = NO;  // A later shown frame supersedes a dropped alt-ref.
        } else if (info & kVTDecodeInfo_FrameDropped) {
          dropped = YES;
        }
      });
  // Synchronous decode: the handler has normally run already; make sure.
  VTDecompressionSessionWaitForAsynchronousFrames(_session);
  CFRelease(sampleBuffer);

  const OSStatus failure = err != noErr ? err : callbackStatus;
  _lastStatus = failure;
  if (failure != noErr) {
    if (output) CVPixelBufferRelease(output);
    *status = (failure == kVTInvalidSessionErr || failure == kVTVideoDecoderMalfunctionErr)
                  ? MiniPlayerDecodeStatusSessionInvalid
                  : MiniPlayerDecodeStatusError;
    return NULL;
  }
  if (!output || !outputFrame || dropped) {
    if (output) CVPixelBufferRelease(output);
    *status = MiniPlayerDecodeStatusNoFrame;
    return NULL;
  }
  MiniPlayerAttachColorInfo(output, _format);
  *status = MiniPlayerDecodeStatusFrame;
  return output;
}

@end

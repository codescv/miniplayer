#import "MiniPlayerSoftwareVideoDecoder.h"

#include <errno.h>
#include <string.h>

#include <dav1d/dav1d.h>
#include <vpx/vp8dx.h>
#include <vpx/vpx_decoder.h>
#include <vpx/vpx_image.h>

/// Planar YUV source description (libvpx `vpx_image_t` / dav1d `Dav1dPicture`).
typedef struct {
  const uint8_t *planes[3];
  ptrdiff_t strides[3];
  int width;
  int height;
  int chromaShiftX;
  int chromaShiftY;
  int bytesPerSample;
  int bitDepth;
  BOOL monochrome;
} MPYUVImage;

static inline uint8_t MPDownshift(uint16_t v, int shift) {
  int r = (v + (1 << (shift - 1))) >> shift;
  return (uint8_t)(r > 255 ? 255 : r);
}

/// Planar 8/10/12-bit YUV (4:2:0, 4:2:2, 4:4:4, 4:0:0) → NV12 (8-bit 4:2:0).
static BOOL MPWriteNV12(const MPYUVImage *img, CVPixelBufferRef pb) {
  if (CVPixelBufferLockBaseAddress(pb, 0) != kCVReturnSuccess) return NO;
  uint8_t *dstY = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 0);
  uint8_t *dstUV = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 1);
  const size_t strideY = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
  const size_t strideUV = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
  const int w = MIN(img->width, (int)CVPixelBufferGetWidthOfPlane(pb, 0));
  const int h = MIN(img->height, (int)CVPixelBufferGetHeightOfPlane(pb, 0));
  const int cw = MIN((w + 1) / 2, (int)CVPixelBufferGetWidthOfPlane(pb, 1));
  const int ch = MIN((h + 1) / 2, (int)CVPixelBufferGetHeightOfPlane(pb, 1));
  const int shift = img->bitDepth - 8;

  // Luma.
  for (int y = 0; y < h; ++y) {
    const uint8_t *src = img->planes[0] + y * img->strides[0];
    uint8_t *dst = dstY + y * strideY;
    if (img->bytesPerSample == 1) {
      memcpy(dst, src, (size_t)w);
    } else {
      const uint16_t *s16 = (const uint16_t *)src;
      if (shift <= 0) {
        for (int x = 0; x < w; ++x) dst[x] = (uint8_t)(s16[x] > 255 ? 255 : s16[x]);
      } else {
        for (int x = 0; x < w; ++x) dst[x] = MPDownshift(s16[x], shift);
      }
    }
  }

  // Chroma: interleave U/V, decimating 4:2:2 / 4:4:4 to 4:2:0.
  for (int y = 0; y < ch; ++y) {
    uint8_t *dst = dstUV + y * strideUV;
    if (img->monochrome || !img->planes[1] || !img->planes[2]) {
      memset(dst, 128, (size_t)cw * 2);
      continue;
    }
    const int srcRow = (y << 1) >> img->chromaShiftY;
    const uint8_t *u = img->planes[1] + srcRow * img->strides[1];
    const uint8_t *v = img->planes[2] + srcRow * img->strides[2];
    const int xStep = img->chromaShiftX ? 1 : 2;
    if (img->bytesPerSample == 1) {
      if (xStep == 1) {
        for (int x = 0; x < cw; ++x) {
          dst[2 * x] = u[x];
          dst[2 * x + 1] = v[x];
        }
      } else {
        for (int x = 0; x < cw; ++x) {
          dst[2 * x] = u[2 * x];
          dst[2 * x + 1] = v[2 * x];
        }
      }
    } else {
      const uint16_t *u16 = (const uint16_t *)u;
      const uint16_t *v16 = (const uint16_t *)v;
      for (int x = 0; x < cw; ++x) {
        const int sx = x * xStep;
        if (shift <= 0) {
          dst[2 * x] = (uint8_t)(u16[sx] > 255 ? 255 : u16[sx]);
          dst[2 * x + 1] = (uint8_t)(v16[sx] > 255 ? 255 : v16[sx]);
        } else {
          dst[2 * x] = MPDownshift(u16[sx], shift);
          dst[2 * x + 1] = MPDownshift(v16[sx], shift);
        }
      }
    }
  }
  CVPixelBufferUnlockBaseAddress(pb, 0);
  return YES;
}

/// dav1d may keep references to input data past `decodeAV1:` (frame / tile
/// threads); the sample stays retained until dav1d releases it.
static void MPDav1dReleaseSample(const uint8_t *data, void *cookie) {
  (void)data;
  if (cookie) CFRelease(cookie);
}

@implementation MiniPlayerSoftwareVideoDecoder {
  MiniPlayerVideoFormat *_format;
  int _threads;
  // libvpx
  vpx_codec_ctx_t _vpx;
  BOOL _vpxOpen;
  // dav1d
  Dav1dContext *_dav1d;
  // Output pool.
  CVPixelBufferPoolRef _pool;
  int _poolWidth;
  int _poolHeight;
}

+ (BOOL)supportsCodec:(MiniPlayerVideoCodec)codec {
  switch (codec) {
    case MiniPlayerVideoCodecVP8:
    case MiniPlayerVideoCodecVP9:
    case MiniPlayerVideoCodecAV1:
      return YES;
  }
  return NO;
}

- (nullable instancetype)initWithFormat:(MiniPlayerVideoFormat *)format threads:(int)threads {
  self = [super init];
  if (!self) return nil;
  _format = format;
  _threads =
      threads > 0 ? threads : (int)MAX(1, MIN(4, [NSProcessInfo processInfo].activeProcessorCount));
  if (![self openDecoder]) return nil;
  return self;
}

- (void)dealloc {
  [self closeDecoder];
  if (_pool) CVPixelBufferPoolRelease(_pool);
}

- (BOOL)isHardwareAccelerated {
  return NO;
}

- (BOOL)openDecoder {
  if (_format.codec == MiniPlayerVideoCodecAV1) {
    Dav1dSettings settings;
    dav1d_default_settings(&settings);
    settings.n_threads = _threads;
    // One frame in, one frame out: lowest latency, exact seek-to-target.
    settings.max_frame_delay = 1;
    settings.apply_grain = 1;
    settings.logger.cookie = NULL;
    settings.logger.callback = NULL;
    return dav1d_open(&_dav1d, &settings) == 0 && _dav1d != NULL;
  }
  vpx_codec_dec_cfg_t cfg;
  memset(&cfg, 0, sizeof(cfg));
  cfg.threads = (unsigned int)_threads;
  cfg.w = (unsigned int)MAX(0, _format.width);
  cfg.h = (unsigned int)MAX(0, _format.height);
  vpx_codec_iface_t *iface =
      _format.codec == MiniPlayerVideoCodecVP8 ? vpx_codec_vp8_dx() : vpx_codec_vp9_dx();
  if (vpx_codec_dec_init(&_vpx, iface, &cfg, 0) != VPX_CODEC_OK) return NO;
  _vpxOpen = YES;
  if (_format.codec == MiniPlayerVideoCodecVP9 && _threads > 1) {
    vpx_codec_control(&_vpx, VP9D_SET_ROW_MT, 1);
  }
  return YES;
}

- (void)closeDecoder {
  if (_vpxOpen) {
    vpx_codec_destroy(&_vpx);
    _vpxOpen = NO;
  }
  if (_dav1d) dav1d_close(&_dav1d);
  _dav1d = NULL;
}

- (void)flush {
  if (_dav1d) {
    dav1d_flush(_dav1d);
    return;
  }
  // libvpx has no flush API for references; a fresh context guarantees the
  // next keyframe starts from a clean state.
  [self closeDecoder];
  [self openDecoder];
}

- (nullable CVPixelBufferRef)newPixelBufferWidth:(int)width height:(int)height CF_RETURNS_RETAINED {
  if (!_pool || width != _poolWidth || height != _poolHeight) {
    if (_pool) CVPixelBufferPoolRelease(_pool);
    _pool = NULL;
    NSDictionary *attrs = @{
      (id)kCVPixelBufferPixelFormatTypeKey : @(MiniPlayerNV12PixelFormat(_format.fullRange)),
      (id)kCVPixelBufferWidthKey : @(width),
      (id)kCVPixelBufferHeightKey : @(height),
      (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
      (id)kCVPixelBufferMetalCompatibilityKey : @YES,
    };
    NSDictionary *poolAttrs = @{(id)kCVPixelBufferPoolMinimumBufferCountKey : @6};
    if (CVPixelBufferPoolCreate(kCFAllocatorDefault, (__bridge CFDictionaryRef)poolAttrs,
                                (__bridge CFDictionaryRef)attrs, &_pool) != kCVReturnSuccess) {
      _pool = NULL;
      return NULL;
    }
    _poolWidth = width;
    _poolHeight = height;
  }
  CVPixelBufferRef pb = NULL;
  if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool, &pb) != kCVReturnSuccess) {
    return NULL;
  }
  MiniPlayerAttachColorInfo(pb, _format);
  return pb;
}

- (nullable CVPixelBufferRef)convert:(const MPYUVImage *)img CF_RETURNS_RETAINED {
  if (img->width <= 0 || img->height <= 0) return NULL;
  CVPixelBufferRef pb = [self newPixelBufferWidth:img->width height:img->height];
  if (!pb) return NULL;
  if (!MPWriteNV12(img, pb)) {
    CVPixelBufferRelease(pb);
    return NULL;
  }
  return pb;
}

- (nullable CVPixelBufferRef)decodeSample:(NSData *)sample
                              outputFrame:(BOOL)outputFrame
                                   status:(MiniPlayerDecodeStatus *)status {
  *status = MiniPlayerDecodeStatusError;
  if (sample.length == 0) return NULL;
  return _format.codec == MiniPlayerVideoCodecAV1
             ? [self decodeAV1:sample outputFrame:outputFrame status:status]
             : [self decodeVPX:sample outputFrame:outputFrame status:status];
}

- (nullable CVPixelBufferRef)decodeVPX:(NSData *)sample
                           outputFrame:(BOOL)outputFrame
                                status:(MiniPlayerDecodeStatus *)status CF_RETURNS_RETAINED {
  if (!_vpxOpen) return NULL;
  if (vpx_codec_decode(&_vpx, sample.bytes, (unsigned int)sample.length, NULL, 0) != VPX_CODEC_OK) {
    return NULL;
  }
  vpx_codec_iter_t iter = NULL;
  vpx_image_t *img = NULL;
  vpx_image_t *last = NULL;
  while ((img = vpx_codec_get_frame(&_vpx, &iter)) != NULL) {
    last = img;
    _decodedPictureCount++;
  }
  if (!last || !outputFrame) {
    *status = MiniPlayerDecodeStatusNoFrame;
    return NULL;
  }
  const BOOL high = (last->fmt & VPX_IMG_FMT_HIGHBITDEPTH) != 0;
  MPYUVImage yuv = {
      .planes = {last->planes[VPX_PLANE_Y], last->planes[VPX_PLANE_U], last->planes[VPX_PLANE_V]},
      .strides = {last->stride[VPX_PLANE_Y], last->stride[VPX_PLANE_U], last->stride[VPX_PLANE_V]},
      .width = (int)last->d_w,
      .height = (int)last->d_h,
      .chromaShiftX = (int)last->x_chroma_shift,
      .chromaShiftY = (int)last->y_chroma_shift,
      .bytesPerSample = high ? 2 : 1,
      .bitDepth = high ? (int)last->bit_depth : 8,
      .monochrome = NO,
  };
  CVPixelBufferRef pb = [self convert:&yuv];
  *status = pb ? MiniPlayerDecodeStatusFrame : MiniPlayerDecodeStatusError;
  return pb;
}

- (nullable CVPixelBufferRef)decodeAV1:(NSData *)sample
                           outputFrame:(BOOL)outputFrame
                                status:(MiniPlayerDecodeStatus *)status CF_RETURNS_RETAINED {
  if (!_dav1d) return NULL;
  NSData *owned = [sample copy];  // Immutable NSData: retain, no byte copy.
  void *cookie = (void *)CFBridgingRetain(owned);
  Dav1dData data;
  memset(&data, 0, sizeof(data));
  if (dav1d_data_wrap(&data, owned.bytes, owned.length, MPDav1dReleaseSample, cookie) != 0) {
    CFRelease(cookie);
    return NULL;
  }
  Dav1dPicture picture;
  memset(&picture, 0, sizeof(picture));
  BOOL havePicture = NO;
  BOOL failed = NO;
  int spins = 0;
  while (data.sz > 0 && spins++ < 64) {
    const int sent = dav1d_send_data(_dav1d, &data);
    if (sent < 0 && sent != DAV1D_ERR(EAGAIN)) {
      failed = YES;
      break;
    }
    Dav1dPicture p;
    memset(&p, 0, sizeof(p));
    const int got = dav1d_get_picture(_dav1d, &p);
    if (got == 0) {
      if (havePicture) dav1d_picture_unref(&picture);
      picture = p;
      havePicture = YES;
      _decodedPictureCount++;
    } else if (got != DAV1D_ERR(EAGAIN)) {
      failed = YES;
      break;
    }
  }
  if (data.sz > 0) dav1d_data_unref(&data);
  if (!failed) {
    // Drain every ready picture (normally at most one with max_frame_delay = 1);
    // keep the newest.
    for (;;) {
      Dav1dPicture p;
      memset(&p, 0, sizeof(p));
      if (dav1d_get_picture(_dav1d, &p) != 0) break;
      if (havePicture) dav1d_picture_unref(&picture);
      picture = p;
      havePicture = YES;
      _decodedPictureCount++;
    }
  }
  if (failed && !havePicture) return NULL;
  if (!havePicture || !outputFrame) {
    if (havePicture) dav1d_picture_unref(&picture);
    *status = MiniPlayerDecodeStatusNoFrame;
    return NULL;
  }
  const enum Dav1dPixelLayout layout = picture.p.layout;
  MPYUVImage yuv = {
      .planes = {(const uint8_t *)picture.data[0], (const uint8_t *)picture.data[1],
                 (const uint8_t *)picture.data[2]},
      .strides = {picture.stride[0], picture.stride[1], picture.stride[1]},
      .width = picture.p.w,
      .height = picture.p.h,
      .chromaShiftX = layout == DAV1D_PIXEL_LAYOUT_I444 ? 0 : 1,
      .chromaShiftY = layout == DAV1D_PIXEL_LAYOUT_I420 ? 1 : 0,
      .bytesPerSample = picture.p.bpc > 8 ? 2 : 1,
      .bitDepth = picture.p.bpc,
      .monochrome = layout == DAV1D_PIXEL_LAYOUT_I400,
  };
  CVPixelBufferRef pb = [self convert:&yuv];
  dav1d_picture_unref(&picture);
  *status = pb ? MiniPlayerDecodeStatusFrame : MiniPlayerDecodeStatusError;
  return pb;
}

@end

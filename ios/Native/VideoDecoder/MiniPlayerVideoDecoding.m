#import "MiniPlayerVideoDecoding.h"

@implementation MiniPlayerVideoFormat

- (instancetype)init {
  self = [super init];
  if (self) {
    _codec = MiniPlayerVideoCodecVP9;
    _bitDepth = 8;
    _colorPrimaries = 1;
    _transferCharacteristics = 1;
    _matrixCoefficients = 1;
  }
  return self;
}

@end

static CFStringRef MPPrimaries(int32_t code) {
  switch (code) {
    case 5:
      return kCVImageBufferColorPrimaries_EBU_3213;
    case 6:
    case 7:
      return kCVImageBufferColorPrimaries_SMPTE_C;
    case 9:
      return kCVImageBufferColorPrimaries_ITU_R_2020;
    case 11:
      return kCVImageBufferColorPrimaries_DCI_P3;
    case 12:
      return kCVImageBufferColorPrimaries_P3_D65;
    default:
      return kCVImageBufferColorPrimaries_ITU_R_709_2;
  }
}

static CFStringRef MPTransfer(int32_t code) {
  switch (code) {
    case 7:
      return kCVImageBufferTransferFunction_SMPTE_240M_1995;
    case 16:
      return kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ;
    case 18:
      return kCVImageBufferTransferFunction_ITU_R_2100_HLG;
    default:
      return kCVImageBufferTransferFunction_ITU_R_709_2;
  }
}

static CFStringRef MPMatrix(int32_t code, int32_t height) {
  switch (code) {
    case 1:
      return kCVImageBufferYCbCrMatrix_ITU_R_709_2;
    case 5:
    case 6:
      return kCVImageBufferYCbCrMatrix_ITU_R_601_4;
    case 7:
      return kCVImageBufferYCbCrMatrix_SMPTE_240M_1995;
    case 9:
    case 10:
      return kCVImageBufferYCbCrMatrix_ITU_R_2020;
    default:
      // Unspecified: SD content is conventionally BT.601, HD BT.709.
      return height > 0 && height < 720 ? kCVImageBufferYCbCrMatrix_ITU_R_601_4
                                        : kCVImageBufferYCbCrMatrix_ITU_R_709_2;
  }
}

void MiniPlayerAttachColorInfo(CVPixelBufferRef pixelBuffer, MiniPlayerVideoFormat *format) {
  if (!pixelBuffer) return;
  CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey,
                        MPPrimaries(format.colorPrimaries), kCVAttachmentMode_ShouldPropagate);
  CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey,
                        MPTransfer(format.transferCharacteristics),
                        kCVAttachmentMode_ShouldPropagate);
  CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey,
                        MPMatrix(format.matrixCoefficients, format.height),
                        kCVAttachmentMode_ShouldPropagate);
}

OSType MiniPlayerNV12PixelFormat(BOOL fullRange) {
  return fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                   : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
}

CFStringRef MiniPlayerPrimariesForCode(int32_t code) { return MPPrimaries(code); }
CFStringRef MiniPlayerTransferForCode(int32_t code) { return MPTransfer(code); }
CFStringRef MiniPlayerMatrixForCode(int32_t code, int32_t height) { return MPMatrix(code, height); }

// Hybrid video decoder: VideoToolbox hardware first (VP9 via Apple's
// supplemental decoder on iOS 26.2+, AV1 on A17 Pro / M3+), libvpx / dav1d
// software otherwise or whenever the hardware path fails, always producing
// NV12 `CVPixelBuffer`s.

import CoreMedia
import CoreVideo
import Foundation

public enum VideoDecodeError: Error, Equatable {
  case unsupportedCodec(String)
  case decoderUnavailable
  /// Decoder state was reset (session invalidated / switched to software): resume decoding from the
  /// previous keyframe.
  case needsKeyframeResync
  case corruptFrame
}

/// Not thread-safe: drive it from the renderer's serial decode queue.
public final class HybridVideoDecoder {
  public enum Backend: String, Sendable {
    case videoToolbox
    case software
  }

  public private(set) var backend: Backend
  public let track: MP4VideoTrackInfo
  private var decoder: MiniPlayerVideoDecoding
  private let format: MiniPlayerVideoFormat
  /// Hardware failures before the software decoder takes over for good.
  private var hardwareFailures = 0

  public init(track: MP4VideoTrackInfo, allowHardware: Bool = true) throws {
    guard let format = Self.makeFormat(track: track) else {
      throw VideoDecodeError.unsupportedCodec(track.fourCC)
    }
    self.track = track
    self.format = format
    if allowHardware, MiniPlayerHardwareVideoDecoder.isHardwareDecodeSupported(for: format.codec),
      let hw = MiniPlayerHardwareVideoDecoder(format: format)
    {
      decoder = hw
      backend = .videoToolbox
    } else if let sw = MiniPlayerSoftwareVideoDecoder(format: format, threads: 0) {
      decoder = sw
      backend = .software
    } else {
      throw VideoDecodeError.decoderUnavailable
    }
  }

  /// True when MiniPlayer can decode this track (software path always exists for VP8 / VP9 / AV1).
  public static func canDecode(track: MP4VideoTrackInfo) -> Bool {
    makeFormat(track: track) != nil
  }

  public static func isHardwareDecodeSupported(codec: MP4VideoCodec) -> Bool {
    guard let c = decoderCodec(codec) else { return false }
    return MiniPlayerHardwareVideoDecoder.isHardwareDecodeSupported(for: c)
  }

  static func decoderCodec(_ codec: MP4VideoCodec) -> MiniPlayerVideoCodec? {
    switch codec {
    case .vp8: return .vp8
    case .vp9: return .vp9
    case .av1: return .av1
    default: return nil
    }
  }

  static func makeFormat(track: MP4VideoTrackInfo) -> MiniPlayerVideoFormat? {
    guard let codec = decoderCodec(track.codec) else { return nil }
    let f = MiniPlayerVideoFormat()
    f.codec = codec
    f.width = Int32(track.width)
    f.height = Int32(track.height)
    f.bitDepth = Int32(track.bitDepth)
    let color = track.effectiveColor
    f.fullRange = color.fullRange
    f.colorPrimaries = Int32(color.colorPrimaries)
    f.transferCharacteristics = Int32(color.transferCharacteristics)
    f.matrixCoefficients = Int32(color.matrixCoefficients)
    if let vpcC = track.vpcC {
      f.vpcCPayload = vpcC.videoToolboxPayload
    } else if codec == .vp9 {
      // Minimal record so VideoToolbox still gets profile 0 / 8-bit 4:2:0.
      f.vpcCPayload =
        MP4VPCodecConfiguration(
          version: 1, profile: 0, level: 0, bitDepth: 8, chromaSubsampling: 1,
          fullRange: color.fullRange, colorPrimaries: UInt8(clamping: color.colorPrimaries),
          transferCharacteristics: UInt8(clamping: color.transferCharacteristics),
          matrixCoefficients: UInt8(clamping: color.matrixCoefficients)
        ).videoToolboxPayload
    }
    f.av1CPayload = track.av1C?.payload
    return f
  }

  /// Decodes one sample. Returns the shown frame (nil for hidden frames or when `outputFrame` is
  /// false). Throws `.needsKeyframeResync` after a backend reset, `.corruptFrame` for undecodable
  /// data.
  public func decode(_ sample: Data, outputFrame: Bool) throws -> CVPixelBuffer? {
    var status = MiniPlayerDecodeStatus.noFrame
    let pb = decoder.decode(sample: sample, outputFrame: outputFrame, status: &status)
    switch status {
    case .frame, .noFrame:
      return pb
    case .sessionInvalid:
      if let hw = decoder as? MiniPlayerHardwareVideoDecoder, hardwareFailures < 3,
        hw.recreateSession()
      {
        hardwareFailures += 1
      } else {
        try switchToSoftware()
      }
      throw VideoDecodeError.needsKeyframeResync
    case .error:
      if backend == .videoToolbox {
        try switchToSoftware()
        throw VideoDecodeError.needsKeyframeResync
      }
      throw VideoDecodeError.corruptFrame
    @unknown default:
      throw VideoDecodeError.corruptFrame
    }
  }

  public func flush() {
    decoder.flush()
  }

  /// Returning to the foreground: VideoToolbox sessions are commonly invalidated while suspended,
  /// so rebuild proactively.
  public func prepareForForeground() {
    if let hw = decoder as? MiniPlayerHardwareVideoDecoder, !hw.recreateSession() {
      try? switchToSoftware()
    }
  }

  private func switchToSoftware() throws {
    guard backend != .software else { return }
    guard let sw = MiniPlayerSoftwareVideoDecoder(format: format, threads: 0) else {
      throw VideoDecodeError.decoderUnavailable
    }
    decoder = sw
    backend = .software
  }
}

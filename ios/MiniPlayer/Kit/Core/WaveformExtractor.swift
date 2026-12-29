// Waveform overview for the Practice Deck scrubber: streams the file through
// AVAudioFile in chunks, computes the RMS of each of `barCount` equal time
// slices (vDSP_rmsqv, channels averaged) and normalizes to 0...1. Results are
// cached in memory and on disk (Caches/MiniPlayer/waveforms/<id>.wf, raw
// Float32 little-endian).

import AVFoundation
import Accelerate
import Foundation

public enum WaveformError: Error, Equatable {
  case unreadable
  case empty
}

public final class WaveformExtractor: @unchecked Sendable {
  public static let shared = WaveformExtractor()
  public static let defaultBarCount = 240

  private let lock = NSLock()
  private var memory: [String: [Float]] = [:]
  public let directory: URL

  public init(directory: URL? = nil) {
    if let directory {
      self.directory = directory
    } else {
      let caches =
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory
      self.directory = caches.appendingPathComponent("MiniPlayer/waveforms", isDirectory: true)
    }
  }

  private func diskURL(_ trackID: String) -> URL {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
    var name = String(trackID.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    if name.isEmpty { name = "_" }
    return directory.appendingPathComponent(name + ".wf")
  }

  /// Memory, then disk cache lookup.
  public func cachedBars(trackID: String) -> [Float]? {
    lock.lock()
    defer { lock.unlock() }
    if let bars = memory[trackID] { return bars }
    guard let data = try? Data(contentsOf: diskURL(trackID)), !data.isEmpty,
      data.count % MemoryLayout<Float>.size == 0
    else { return nil }
    let bars: [Float] = data.withUnsafeBytes { raw in
      raw.bindMemory(to: UInt32.self).map { Float(bitPattern: UInt32(littleEndian: $0)) }
    }
    memory[trackID] = bars
    return bars
  }

  /// Decodes the file and returns `barCount` normalized RMS bars (cached).
  public func extract(fileURL: URL, trackID: String, barCount: Int = 240) throws -> [Float] {
    if let cached = cachedBars(trackID: trackID), cached.count == barCount { return cached }
    let bars = try Self.computeBars(fileURL: fileURL, barCount: barCount)
    store(bars, trackID: trackID)
    return bars
  }

  private func store(_ bars: [Float], trackID: String) {
    lock.lock()
    defer { lock.unlock() }
    memory[trackID] = bars
    var data = Data(capacity: bars.count * 4)
    for b in bars {
      var le = b.bitPattern.littleEndian
      withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? data.write(to: diskURL(trackID), options: .atomic)
  }

  public func cacheSizeBytes() -> Int64 {
    lock.lock()
    defer { lock.unlock() }
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.fileSizeKey])
    else { return 0 }
    return files.reduce(Int64(0)) { sum, url in
      sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
  }

  public func clearCache() {
    lock.lock()
    defer { lock.unlock() }
    memory.removeAll()
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: Decoding

  static func computeBars(fileURL: URL, barCount: Int) throws -> [Float] {
    let count = max(1, barCount)
    let file: AVAudioFile
    do {
      file = try PlayableAudioSource.openAudioFile(fileURL)
    } catch {
      throw WaveformError.unreadable
    }
    let format = file.processingFormat
    let totalFrames = file.length
    guard totalFrames > 0, format.channelCount > 0 else { throw WaveformError.empty }
    let channels = Int(format.channelCount)
    let chunk: AVAudioFrameCount = 32_768
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
      throw WaveformError.unreadable
    }

    // Accumulate sum of squares per bar (frames mapped proportionally to bars).
    var sumSq = [Double](repeating: 0, count: count)
    var frames = [Int64](repeating: 0, count: count)
    var position: Int64 = 0
    var mono = [Float](repeating: 0, count: Int(chunk))

    while position < totalFrames {
      do {
        try file.read(into: buffer, frameCount: chunk)
      } catch {
        if position == 0 { throw WaveformError.unreadable }
        break
      }
      let n = Int(buffer.frameLength)
      if n == 0 { break }
      guard let data = buffer.floatChannelData else { throw WaveformError.unreadable }
      // Average channels into `mono`.
      mono.withUnsafeMutableBufferPointer { m in
        let mp = m.baseAddress!
        vDSP_mmov(data[0], mp, vDSP_Length(n), 1, vDSP_Length(n), vDSP_Length(n))
        if channels > 1 {
          for c in 1..<channels { vDSP_vadd(mp, 1, data[c], 1, mp, 1, vDSP_Length(n)) }
          var scale = 1 / Float(channels)
          vDSP_vsmul(mp, 1, &scale, mp, 1, vDSP_Length(n))
        }
      }
      // Split this chunk at bar boundaries; vDSP_rmsqv per segment.
      var i = 0
      while i < n {
        let globalFrame = position + Int64(i)
        let bar = min(count - 1, Int(globalFrame * Int64(count) / totalFrames))
        let barEnd = (Int64(bar + 1) * totalFrames + Int64(count) - 1) / Int64(count)
        let segEnd = Int(min(Int64(n), max(barEnd - position, Int64(i + 1))))
        let len = segEnd - i
        var rms: Float = 0
        mono.withUnsafeBufferPointer { m in
          vDSP_rmsqv(m.baseAddress! + i, 1, &rms, vDSP_Length(len))
        }
        sumSq[bar] += Double(rms) * Double(rms) * Double(len)
        frames[bar] += Int64(len)
        i = segEnd
      }
      position += Int64(n)
    }

    var bars = [Float](repeating: 0, count: count)
    for b in 0..<count where frames[b] > 0 {
      bars[b] = Float((sumSq[b] / Double(frames[b])).squareRoot())
    }
    var peak: Float = 0
    vDSP_maxv(bars, 1, &peak, vDSP_Length(count))
    guard peak > 0, peak.isFinite else { return bars.map { _ in 0 } }
    let inv = 1 / peak
    return bars.map { v in
      let x = v * inv
      return min(1, max(0, x.isFinite ? x : 0))
    }
  }
}

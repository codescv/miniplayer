// MiniPlayer (Play) for iOS — on-demand download + validation of Meta Research's
// `htdemucs_6s.onnx` (~105 MB) used for offline 5-stem separation.
//
// Mirrors Android `StemModelManager`: `isModelReady` is true ONLY when a valid
// ONNX file (> 20,000,000 bytes, ModelProto header) exists on disk. There is no
// bundled / heuristic fallback model.

import Foundation

public final class StemModelManager: @unchecked Sendable {
  public static let modelFileName = "htdemucs_6s.onnx"
  public static let modelDownloadURL = URL(
    string: "https://github.com/codescv/miniplayer/releases/download/v1.0.10/htdemucs_6s.onnx")!
  public static let modelFallbackURL = URL(
    string: "https://github.com/codescv/miniplayer/releases/latest/download/htdemucs_6s.onnx")!
  public static let minValidModelBytes: Int64 = 20_000_000
  public static let expectedModelBytes: Int64 = 110_242_365
  public static let userAgent = "MiniPlayer-iOS/\(AppInfo.version)"

  /// Directory holding `htdemucs_6s.onnx` (`Application Support/MiniPlayer/models` by default).
  public let modelDirectory: URL

  public var modelFileURL: URL { modelDirectory.appendingPathComponent(Self.modelFileName) }

  public init(modelDirectory: URL = StemModelManager.defaultModelDirectory()) {
    self.modelDirectory = modelDirectory
  }

  /// `Application Support/MiniPlayer/models` (created on demand, excluded from iCloud backup).
  public static func defaultModelDirectory() -> URL {
    let fm = FileManager.default
    let support =
      fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    var dir = support.appendingPathComponent("MiniPlayer", isDirectory: true)
      .appendingPathComponent("models", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? dir.setResourceValues(values)
    return dir
  }

  /// True only when a valid `htdemucs_6s.onnx` is installed.
  public var isModelReady: Bool { Self.validateOnnxModelFile(modelFileURL) }

  /// Validates that `url` is a regular file larger than 20,000,000 bytes that starts with an ONNX
  /// `ModelProto` wire header (`0x08` = field 1 `ir_version` varint, `ir_version` in 1...30), which
  /// rejects HTML / JSON error pages and truncated downloads.
  public static func validateOnnxModelFile(_ url: URL) -> Bool {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
      let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      let size = (attrs[.size] as? NSNumber)?.int64Value, size > minValidModelBytes,
      let fh = try? FileHandle(forReadingFrom: url)
    else { return false }
    defer { try? fh.close() }
    guard let hdr = try? fh.read(upToCount: 64), hdr.count >= 16 else { return false }
    let tag = hdr[hdr.startIndex]
    let irVersion = hdr[hdr.startIndex + 1]
    return tag == 0x08 && (1...30).contains(irVersion)
  }

  /// Deletes the installed model (and any partial download).
  public func deleteModel() {
    try? FileManager.default.removeItem(at: modelFileURL)
    try? FileManager.default.removeItem(at: modelFileURL.appendingPathExtension("tmp"))
  }

  /// Downloads `htdemucs_6s.onnx`, trying each candidate URL in order (redirects are followed),
  /// reporting byte-level progress (0.01...0.99, then 1.0), honoring Task cancellation, and
  /// atomically installing `<model>.tmp` → `htdemucs_6s.onnx` only after validation.
  /// Returns immediately if a valid model is already installed.
  @discardableResult
  public func downloadModel(
    candidateURLs: [URL] = [StemModelManager.modelDownloadURL, StemModelManager.modelFallbackURL],
    onProgress: @escaping @Sendable (Float) -> Void
  ) async throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
    let dest = modelFileURL
    if Self.validateOnnxModelFile(dest) {
      onProgress(1.0)
      return dest
    }
    let tmp = dest.appendingPathExtension("tmp")
    var lastError: Error?
    for url in candidateURLs {
      try Task.checkCancellation()
      try? fm.removeItem(at: tmp)
      do {
        try await ModelDownloader.download(from: url, to: tmp, onProgress: onProgress)
        try Task.checkCancellation()
        guard Self.validateOnnxModelFile(tmp) else {
          let size =
            ((try? fm.attributesOfItem(atPath: tmp.path))?[.size] as? NSNumber)?.int64Value ?? 0
          try? fm.removeItem(at: tmp)
          throw StemModelError.invalidModelFile(sizeKB: size / 1024)
        }
        if rename(tmp.path, dest.path) != 0 {
          let err = String(cString: strerror(errno))
          try? fm.removeItem(at: tmp)
          throw StemModelError.installFailed(err)
        }
        onProgress(1.0)
        return dest
      } catch {
        try? fm.removeItem(at: tmp)
        if error is CancellationError || Task.isCancelled { throw CancellationError() }
        if let urlError = error as? URLError, urlError.code == .cancelled {
          throw CancellationError()
        }
        lastError = error
      }
    }
    throw lastError ?? StemModelError.downloadFailed(L10n.t(.stemModelDownloadFailedFallback))
  }
}

public enum StemModelError: Error, LocalizedError {
  case httpStatus(Int)
  case invalidModelFile(sizeKB: Int64)
  case installFailed(String)
  case downloadFailed(String)

  public var errorDescription: String? {
    switch self {
    case .httpStatus(let code): return L10n.f(.stemModelHttpStatus, code)
    case .invalidModelFile(let kb): return L10n.f(.stemModelInvalidFile, kb)
    case .installFailed(let m): return L10n.f(.stemModelInstallFailed, m)
    case .downloadFailed(let m): return m
    }
  }
}

/// One-shot URLSession download task with byte progress, bridged to async/await with
/// cooperative cancellation. The finished file is moved to `destination` inside the delegate
/// callback (before URLSession deletes its temporary file).
private final class ModelDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let destination: URL
  private let onProgress: @Sendable (Float) -> Void
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Void, Error>?
  private var moveError: Error?
  private var httpError: Error?
  private var lastReported: Float = 0

  private init(destination: URL, onProgress: @escaping @Sendable (Float) -> Void) {
    self.destination = destination
    self.onProgress = onProgress
  }

  static func download(
    from url: URL, to destination: URL, onProgress: @escaping @Sendable (Float) -> Void
  ) async throws {
    let delegate = ModelDownloader(destination: destination, onProgress: onProgress)
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 60 * 60
    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var request = URLRequest(url: url)
    request.setValue(StemModelManager.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("application/octet-stream, */*", forHTTPHeaderField: "Accept")
    let task = session.downloadTask(with: request)
    onProgress(0.01)
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        if Task.isCancelled {
          cont.resume(throwing: CancellationError())
          return
        }
        delegate.lock.lock()
        delegate.continuation = cont
        delegate.lock.unlock()
        task.resume()
      }
    } onCancel: {
      task.cancel()
    }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    let expected =
      totalBytesExpectedToWrite > 0
      ? totalBytesExpectedToWrite : StemModelManager.expectedModelBytes
    let p = min(max(Float(Double(totalBytesWritten) / Double(expected)), 0.01), 0.99)
    if p - lastReported >= 0.002 || p >= 0.99 {
      lastReported = p
      onProgress(p)
    }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode)
    {
      httpError = StemModelError.httpStatus(http.statusCode)
      return
    }
    do {
      try? FileManager.default.removeItem(at: destination)
      try FileManager.default.moveItem(at: location, to: destination)
    } catch {
      moveError = error
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    lock.lock()
    let cont = continuation
    continuation = nil
    lock.unlock()
    if let error {
      cont?.resume(throwing: error)
    } else if let e = httpError ?? moveError {
      cont?.resume(throwing: e)
    } else {
      cont?.resume()
    }
  }
}

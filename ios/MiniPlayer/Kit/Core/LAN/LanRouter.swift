// LAN Web Studio REST API: a pure route table plus the request handler that
// maps HTTP requests onto `LibraryStore` operations. Socket-free, so every
// endpoint is unit-testable with in-memory `HTTPRequest`s.

import Foundation

// MARK: - Routes

public enum LanRoute: Sendable, Equatable {
  case page
  case status
  case tracks
  case track(String)
  case trackMetadata(String)
  case trackMetadataReset(String)
  case trackCandidates(String)
  case trackCandidatesApply(String)
  case upload
  case stream(String)
  case artwork(String)
  case playlists
  case playlist(String)
  case playlistRename(String)
  case playlistPracticeMode(String)
  case playlistItems(String)
  case playlistItem(String, String)
  case playlistItemPreset(String, String)
  case playlistReorder(String)
  case practiceAll
  case practice(String)
  case practiceBookmarks(String)
  case practiceBookmark(String, String)
  case tonePresets
  case tonePresetsImport
  case toneArrangements
  case toneArrangementsImport
  case notFound
  case methodNotAllowed(allowed: [String])

  /// True for routes under `/api/` that require the PIN when one is set.
  public var requiresPin: Bool {
    switch self {
    case .page, .status, .notFound, .methodNotAllowed: return false
    default: return true
    }
  }
}

public enum LanRouter {
  /// Resolves a method + percent-decoded path. `HEAD` is accepted wherever
  /// `GET` is. Unknown paths → `.notFound`; known paths with a wrong method →
  /// `.methodNotAllowed`.
  public static func route(method: String, path: String) -> LanRoute {
    let segs = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard let matched = match(segs) else { return .notFound }
    let route = matched.0
    let allowed = matched.1
    let m = method.uppercased()
    let effective = m == "HEAD" ? "GET" : m
    if allowed.contains(effective) { return route }
    var allow = allowed
    if allowed.contains("GET") { allow.append("HEAD") }
    return .methodNotAllowed(allowed: allow)
  }

  private static func match(_ s: [String]) -> (LanRoute, [String])? {
    if s.isEmpty || s == ["index.html"] { return (.page, ["GET"]) }
    guard s.first == "api", s.count >= 2 else { return nil }
    let rest = Array(s.dropFirst())
    switch rest[0] {
    case "status":
      return rest.count == 1 ? (.status, ["GET"]) : nil
    case "upload":
      return rest.count == 1 ? (.upload, ["POST", "PUT"]) : nil
    case "stream":
      return rest.count == 2 ? (.stream(rest[1]), ["GET"]) : nil
    case "artwork":
      return rest.count == 2 ? (.artwork(rest[1]), ["GET"]) : nil
    case "tracks":
      switch rest.count {
      case 1: return (.tracks, ["GET"])
      case 2: return (.track(rest[1]), ["GET"])
      case 3:
        switch rest[2] {
        case "metadata": return (.trackMetadata(rest[1]), ["POST", "PUT", "PATCH"])
        case "candidates": return (.trackCandidates(rest[1]), ["GET"])
        default: return nil
        }
      case 4:
        if rest[2] == "metadata" && rest[3] == "reset" {
          return (.trackMetadataReset(rest[1]), ["POST"])
        }
        if rest[2] == "candidates" && rest[3] == "apply" {
          return (.trackCandidatesApply(rest[1]), ["POST"])
        }
        return nil
      default: return nil
      }
    case "playlists":
      switch rest.count {
      case 1: return (.playlists, ["GET", "POST"])
      case 2: return (.playlist(rest[1]), ["GET", "DELETE"])
      case 3:
        switch rest[2] {
        case "rename": return (.playlistRename(rest[1]), ["POST"])
        case "practice-mode": return (.playlistPracticeMode(rest[1]), ["POST"])
        case "items": return (.playlistItems(rest[1]), ["POST"])
        case "reorder": return (.playlistReorder(rest[1]), ["POST"])
        default: return nil
        }
      case 4:
        return rest[2] == "items" ? (.playlistItem(rest[1], rest[3]), ["DELETE"]) : nil
      case 5:
        return rest[2] == "items" && rest[4] == "preset"
          ? (.playlistItemPreset(rest[1], rest[3]), ["POST"]) : nil
      default: return nil
      }
    case "practice":
      switch rest.count {
      case 1: return (.practiceAll, ["GET"])
      case 2: return (.practice(rest[1]), ["GET", "POST"])
      case 3:
        return rest[2] == "bookmarks" ? (.practiceBookmarks(rest[1]), ["GET", "POST"]) : nil
      case 4:
        return rest[2] == "bookmarks"
          ? (.practiceBookmark(rest[1], rest[3]), ["DELETE"]) : nil
      default: return nil
      }
    case "tone":
      switch rest.count {
      case 2:
        if rest[1] == "presets" { return (.tonePresets, ["GET"]) }
        if rest[1] == "arrangements" { return (.toneArrangements, ["GET"]) }
        return nil
      case 3:
        if rest[1] == "presets" && rest[2] == "import" {
          return (.tonePresetsImport, ["POST"])
        }
        if rest[1] == "arrangements" && rest[2] == "import" {
          return (.toneArrangementsImport, ["POST"])
        }
        return nil
      default: return nil
      }
    default:
      return nil
    }
  }
}

// MARK: - DTOs

/// Track as exposed by `/api/tracks` (display values: override > tag > filename).
public struct LanTrackDTO: Codable, Sendable, Equatable {
  public var id: String
  public var title: String
  public var artist: String
  public var album: String
  public var albumArtist: String
  public var year: Int?
  public var genre: String?
  public var trackNumber: Int?
  public var durationMs: Int64
  public var kind: String
  public var fileName: String
  public var folder: String
  public var fileSize: Int64
  public var addedAt: Date
  public var bpm: Double?
  public var bpmSource: String?
  public var hasArtwork: Bool
  public var overridden: Bool

  public init(_ t: Track, hasArtwork: Bool? = nil) {
    id = t.id
    title = t.displayTitle
    artist = t.displayArtist
    album = t.displayAlbum
    albumArtist = t.displayAlbumArtist
    year = t.displayYear
    genre = t.displayGenre
    trackNumber = t.displayTrackNumber
    durationMs = t.durationMs
    kind = t.kind.rawValue
    fileName = t.location.fileName
    folder = t.location.folderPath
    fileSize = t.fileSize
    addedAt = t.addedAt
    bpm = t.bpm
    bpmSource = t.bpmSource?.rawValue
    self.hasArtwork = hasArtwork ?? (t.artworkFile != nil)
    overridden = t.override != nil
  }
}

public struct LanPlaylistItemDTO: Codable, Sendable, Equatable {
  public var id: String
  public var trackID: String
  public var preset: PracticePreset?
  public var title: String
  public var artist: String
  public var durationMs: Int64
  /// True when the referenced track is no longer in the library.
  public var missing: Bool
}

public struct LanPlaylistDTO: Codable, Sendable, Equatable {
  public var id: String
  public var name: String
  public var isPractice: Bool
  public var createdAt: Date
  public var updatedAt: Date
  public var items: [LanPlaylistItemDTO]
}

public struct LanStatusDTO: Codable, Sendable, Equatable {
  public var app: String
  public var platform: String
  public var version: String
  public var trackCount: Int
  public var playlistCount: Int
  public var pinRequired: Bool
}

public struct LanPracticeDTO: Codable, Sendable, Equatable {
  public var trackID: String
  public var preset: PracticePreset?
  public var bookmarks: [PracticeBookmark]
}

public struct LanPracticeAllDTO: Codable, Sendable, Equatable {
  public var presets: [String: PracticePreset]
  public var bookmarks: [PracticeBookmark]
}

public struct LanUploadResultDTO: Codable, Sendable, Equatable {
  public var file: String
  public var track: LanTrackDTO?
}

public struct LanUploadResponseDTO: Codable, Sendable, Equatable {
  public var file: String
  public var track: LanTrackDTO?
  public var files: [LanUploadResultDTO]
}

public struct LanOKDTO: Codable, Sendable, Equatable {
  public var ok: Bool
}

/// Error raised by API helpers; mapped to `HTTPResponse.error(status, message)`.
public struct LanAPIError: Error, Equatable, Sendable {
  public var status: Int
  public var message: String

  public init(_ status: Int, _ message: String) {
    self.status = status
    self.message = message
  }
}

// MARK: - PIN rate limiter

/// Thread-safe, bounded per-peer PIN brute-force rate limiter with progressive lockout backoff.
public final class LanPinRateLimiter: @unchecked Sendable {
  public static let defaultMaxFailures = 5
  public static let defaultLockoutDurations: [TimeInterval] = [30, 60, 120, 300]
  public static let defaultMaxTrackedPeers = 512
  public static let defaultStaleTTL: TimeInterval = 15 * 60

  private struct Entry {
    var failureCount: Int
    var lockoutLevel: Int
    var lockedUntil: Date
    var lastAttemptAt: Date
  }

  public let maxFailures: Int
  public let lockoutDurations: [TimeInterval]
  public let maxTrackedPeers: Int
  public let staleTTL: TimeInterval

  private let now: @Sendable () -> Date
  private let lock = NSLock()
  private var activePin: String?
  private var entries: [String: Entry] = [:]

  public init(
    maxFailures: Int = LanPinRateLimiter.defaultMaxFailures,
    lockoutDurations: [TimeInterval] = LanPinRateLimiter.defaultLockoutDurations,
    maxTrackedPeers: Int = LanPinRateLimiter.defaultMaxTrackedPeers,
    staleTTL: TimeInterval = LanPinRateLimiter.defaultStaleTTL,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.maxFailures = max(1, maxFailures)
    self.lockoutDurations =
      lockoutDurations.isEmpty ? Self.defaultLockoutDurations : lockoutDurations
    self.maxTrackedPeers = max(1, maxTrackedPeers)
    self.staleTTL = max(1, staleTTL)
    self.now = now
  }

  /// Clears all lockout state if the configured PIN has changed.
  public func syncActivePin(_ pin: String?) {
    lock.lock()
    defer { lock.unlock() }
    if activePin != pin {
      activePin = pin
      entries.removeAll()
    }
  }

  /// Clears all tracked peer failure and lockout entries (e.g. when the user updates the PIN).
  public func resetAll() {
    lock.lock()
    defer { lock.unlock() }
    entries.removeAll()
  }

  /// Number of currently tracked peer buckets (primarily for diagnostics and tests).
  public var trackedPeerCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return entries.count
  }

  /// Returns remaining lockout seconds (`>= 1`) if `peer` is currently locked out, or `nil`.
  public func retryAfterSeconds(for peer: String) -> Int? {
    let key = Self.normalizePeer(peer)
    let current = now()
    lock.lock()
    defer { lock.unlock() }
    guard let entry = entries[key] else { return nil }
    let remaining = entry.lockedUntil.timeIntervalSince(current)
    if remaining > 0 {
      return max(1, Int(ceil(remaining)))
    }
    if isStale(entry, at: current) {
      entries.removeValue(forKey: key)
    }
    return nil
  }

  /// Clears any failure history for `peer` after a valid PIN is presented.
  public func recordSuccess(for peer: String) {
    let key = Self.normalizePeer(peer)
    lock.lock()
    defer { lock.unlock() }
    entries.removeValue(forKey: key)
  }

  /// Records a failed PIN attempt for `peer`. Returns remaining `Retry-After` seconds when this
  /// failure triggers or extends a lockout, or `nil` while still below `maxFailures`.
  public func recordFailure(for peer: String) -> Int? {
    let key = Self.normalizePeer(peer)
    let current = now()
    lock.lock()
    defer { lock.unlock() }

    if var existing = entries[key] {
      let remaining = existing.lockedUntil.timeIntervalSince(current)
      if remaining > 0 {
        return max(1, Int(ceil(remaining)))
      }
      if isStale(existing, at: current) {
        existing = Entry(
          failureCount: 0, lockoutLevel: 0, lockedUntil: .distantPast, lastAttemptAt: current)
      }
      return applyFailure(to: &existing, key: key, at: current)
    }

    evictIfNeeded(at: current)
    var fresh = Entry(
      failureCount: 0, lockoutLevel: 0, lockedUntil: .distantPast, lastAttemptAt: current)
    return applyFailure(to: &fresh, key: key, at: current)
  }

  private func applyFailure(to entry: inout Entry, key: String, at current: Date) -> Int? {
    entry.failureCount += 1
    entry.lastAttemptAt = current
    var retryAfter: Int?
    if entry.failureCount >= maxFailures {
      let idx = min(entry.lockoutLevel, lockoutDurations.count - 1)
      let duration = lockoutDurations[idx]
      entry.lockedUntil = current.addingTimeInterval(duration)
      entry.lockoutLevel = min(entry.lockoutLevel + 1, lockoutDurations.count - 1)
      retryAfter = max(1, Int(ceil(duration)))
    }
    entries[key] = entry
    return retryAfter
  }

  private func isStale(_ entry: Entry, at current: Date) -> Bool {
    guard entry.lockedUntil <= current else { return false }
    let reference = max(entry.lastAttemptAt, entry.lockedUntil)
    return current.timeIntervalSince(reference) >= staleTTL
  }

  private func evictIfNeeded(at current: Date) {
    guard entries.count >= maxTrackedPeers else { return }
    entries = entries.filter { !isStale($0.value, at: current) }
    while entries.count >= maxTrackedPeers {
      // Evict the oldest unlocked entry first so active lockouts are preserved under flood.
      if let unlocked = entries.filter({ $0.value.lockedUntil <= current })
        .min(by: { $0.value.lastAttemptAt < $1.value.lastAttemptAt })
      {
        entries.removeValue(forKey: unlocked.key)
      } else if let soonest = entries.min(by: { $0.value.lockedUntil < $1.value.lockedUntil }) {
        entries.removeValue(forKey: soonest.key)
      } else {
        break
      }
    }
  }

  private static func normalizePeer(_ peer: String) -> String {
    if let canonical = LanAddress.canonicalPeerIP(peer) { return canonical }
    return peer.nonBlank ?? "unknown"
  }
}

// MARK: - Handler

public final class LanAPIHandler: @unchecked Sendable {
  public static let allowedUploadExtensions: Set<String> = [
    "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac", "mp4", "m4v", "mov",
  ]
  /// Directory (inside `uploadsDirectory`) holding in-flight uploads.
  public static let stagingDirectoryName = ".incoming"
  /// Maximum buffered body size for standard JSON / mutating API endpoints.
  public static let maxJSONBodyBytes: Int64 = 4 * 1024 * 1024
  /// Maximum buffered body size for `.playtone` preset imports.
  public static let maxTonePresetImportBytes: Int64 = 32 * 1024 * 1024
  /// Maximum buffered body size for `.playarr` arrangement imports.
  public static let maxToneArrangementImportBytes: Int64 = 4 * 1024 * 1024
  /// Maximum buffered body size for fallback `multipart/form-data` uploads.
  public static let maxMultipartUploadBytes: Int64 = 32 * 1024 * 1024

  private static let mutatingMethods: Set<String> = ["POST", "PUT", "PATCH", "DELETE"]
  private static let allowedFetchSites: Set<String> = ["same-origin", "none"]

  public let store: LibraryStore
  public let uploadsDirectory: URL
  public let pinRateLimiter: LanPinRateLimiter
  private let fileResolver: @Sendable (Track) -> URL?
  private let artworkResolver: @Sendable (Track) -> URL?
  private let onUploadCompleted: @Sendable (URL) async -> Track?
  private let candidateProvider: (@Sendable (Track) async -> [MetadataCandidate])?
  private let toneStore: TonePresetStore?
  private let onTonePresetsImported: (@Sendable (UUID?) async -> Void)?
  private let onToneArrangementsImported: (@Sendable ([String]) async -> Void)?
  private let lock = NSLock()

  public init(
    store: LibraryStore, uploadsDirectory: URL,
    fileResolver: @escaping @Sendable (Track) -> URL?,
    artworkResolver: @escaping @Sendable (Track) -> URL?,
    onUploadCompleted: @escaping @Sendable (URL) async -> Track?,
    candidateProvider: (@Sendable (Track) async -> [MetadataCandidate])?,
    toneStore: TonePresetStore? = nil,
    onTonePresetsImported: (@Sendable (UUID?) async -> Void)? = nil,
    onToneArrangementsImported: (@Sendable ([String]) async -> Void)? = nil,
    pinRateLimiter: LanPinRateLimiter = LanPinRateLimiter()
  ) {
    self.store = store
    self.uploadsDirectory = uploadsDirectory
    self.pinRateLimiter = pinRateLimiter
    self.fileResolver = fileResolver
    self.artworkResolver = artworkResolver
    self.onUploadCompleted = onUploadCompleted
    self.candidateProvider = candidateProvider
    self.toneStore = toneStore
    self.onTonePresetsImported = onTonePresetsImported
    self.onToneArrangementsImported = onToneArrangementsImported
  }

  /// Clears all per-peer PIN lockout state (call whenever `lanPin` is updated or rotated).
  public func resetPinLockouts() {
    pinRateLimiter.resetAll()
  }

  /// App version reported by `/api/status`.
  public var appVersion: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
  }

  // MARK: Entry points

  /// Handles a complete request.
  public func handle(_ req: HTTPRequest, peerIP: String? = nil) async -> HTTPResponse {
    let route = LanRouter.route(method: req.method, path: req.path)
    if let early = preflightResponse(
      route: route, head: req.head, bodyByteCount: Int64(req.body.count), checkUploadBody: false,
      peerIP: peerIP)
    {
      return early
    }
    var response: HTTPResponse
    do {
      response = try await dispatch(route, req)
    } catch let e as LanAPIError {
      response = .error(e.status, e.message)
    } catch {
      response = .error(500, error.localizedDescription)
    }
    if req.method == "HEAD" { response.omitBody = true }
    return response
  }

  /// Early rejection (403 / 404 / 405 / 401 / 429 / 413 / 400 empty upload / 415) based on the head
  /// alone, so the server can refuse a body before receiving it.
  public func preflight(_ head: HTTPRequestHead, peerIP: String? = nil) -> HTTPResponse? {
    preflightResponse(
      route: LanRouter.route(method: head.method, path: head.path), head: head,
      bodyByteCount: 0, checkUploadBody: true, peerIP: peerIP)
  }

  /// True when the request is a raw (non-multipart) upload whose body the
  /// server should stream to disk via `beginStreamingUpload`.
  public func isStreamingUpload(_ head: HTTPRequestHead) -> Bool {
    guard case .upload = LanRouter.route(method: head.method, path: head.path) else {
      return false
    }
    return head.mediaType?.hasPrefix("multipart/") != true
  }

  /// Per-route ceiling for in-memory buffered request bodies, or `nil` for raw streaming uploads
  /// (which stream directly to disk and bypass RAM buffering).
  public func maxBufferedBodyBytes(for head: HTTPRequestHead) -> Int64? {
    maxBufferedBodyBytes(for: LanRouter.route(method: head.method, path: head.path), head: head)
  }

  /// Upload file name from `?name=` or the `X-File-Name` header (percent-decoded).
  public func uploadName(_ head: HTTPRequestHead) -> String? {
    if let n = head.query["name"]?.nonBlank { return n }
    if let h = head.header("x-file-name")?.nonBlank { return h.removingPercentEncoding ?? h }
    return nil
  }

  private func maxBufferedBodyBytes(for route: LanRoute, head: HTTPRequestHead) -> Int64? {
    let method = head.method.uppercased()
    if method == "GET" || method == "HEAD" {
      return 0
    }
    switch route {
    case .upload:
      return isStreamingUpload(head) ? nil : Self.maxMultipartUploadBytes
    case .tonePresetsImport:
      return Self.maxTonePresetImportBytes
    case .toneArrangementsImport:
      return Self.maxToneArrangementImportBytes
    case .notFound, .methodNotAllowed:
      return 0
    default:
      return Self.maxJSONBodyBytes
    }
  }

  private static func isAllowedFetchSite(_ raw: String) -> Bool {
    let normalized = raw.trimmingCharacters(in: .whitespaces).lowercased()
    return allowedFetchSites.contains(normalized)
  }

  private static func payloadTooLargeMessage(for route: LanRoute, method: String, limit: Int64)
    -> String
  {
    let upper = method.uppercased()
    if upper == "GET" || upper == "HEAD" {
      return "Request body not allowed for \(upper)"
    }
    switch route {
    case .tonePresetsImport:
      return "Preset import exceeds 32 MB limit"
    case .toneArrangementsImport:
      return "Arrangement import exceeds 4 MB limit"
    case .upload:
      return "Multipart upload exceeds 32 MB limit"
    default:
      let mb = max(1, limit / (1024 * 1024))
      return "Request body exceeds \(mb) MB limit"
    }
  }

  private func preflightResponse(
    route: LanRoute, head: HTTPRequestHead, bodyByteCount: Int64, checkUploadBody: Bool,
    peerIP: String?
  ) -> HTTPResponse? {
    let origin = head.header("origin")
    let referer = head.header("referer")
    let secFetchSite = head.header("sec-fetch-site")
    let hasBrowserContextHeader = origin != nil || referer != nil || secFetchSite != nil

    let host = head.header("host")
    if let host {
      guard LanAddress.isAllowedHostAuthority(host) else {
        return .error(403, "Disallowed Host header")
      }
    } else if hasBrowserContextHeader {
      return .error(403, "Host header required")
    }

    if Self.mutatingMethods.contains(head.method.uppercased()) {
      if let secFetchSite, !Self.isAllowedFetchSite(secFetchSite) {
        return .error(403, "Cross-site request blocked")
      }
      if let origin {
        guard let host, LanAddress.isSameOrigin(origin, host: host) else {
          return .error(403, "Cross-origin request blocked")
        }
      } else if let referer {
        guard let host, LanAddress.isSameOriginReferer(referer, host: host) else {
          return .error(403, "Cross-origin referer blocked")
        }
      }
    }
    switch route {
    case .notFound:
      return .error(404, "Not found: \(head.path)")
    case .methodNotAllowed(let allowed):
      var r = HTTPResponse.error(405, "Method \(head.method) not allowed")
      r.headers["Allow"] = allowed.joined(separator: ", ")
      return r
    default: break
    }
    if route.requiresPin, let authRejection = checkPin(head, peerIP: peerIP) {
      return authRejection
    }
    if let limit = maxBufferedBodyBytes(for: route, head: head) {
      let effectiveLength = max(head.contentLength, bodyByteCount)
      if effectiveLength > limit {
        return .error(
          413, Self.payloadTooLargeMessage(for: route, method: head.method, limit: limit))
      }
    }
    if case .upload = route, checkUploadBody {
      if head.contentLength <= 0 { return .error(400, "Empty upload") }
      if isStreamingUpload(head) {
        guard let name = uploadName(head) else { return .error(400, "Missing ?name=") }
        do {
          _ = try Self.sanitizeUploadFileName(
            name, language: store.settings.language.resolved())
        } catch let e as LanAPIError {
          return .error(e.status, e.message)
        } catch {
          return .error(400, "Bad file name")
        }
      }
    }
    return nil
  }

  private func checkPin(_ head: HTTPRequestHead, peerIP: String?) -> HTTPResponse? {
    guard let pin = store.settings.lanPin?.nonBlank else {
      pinRateLimiter.syncActivePin(nil)
      return nil
    }
    pinRateLimiter.syncActivePin(pin)
    let bucket = peerIP ?? "unknown"
    if let retryAfter = pinRateLimiter.retryAfterSeconds(for: bucket) {
      return Self.tooManyPinAttemptsResponse(retryAfter: retryAfter)
    }
    if pinAccepted(head) {
      pinRateLimiter.recordSuccess(for: bucket)
      return nil
    }
    let hasCredentialAttempt = head.header("x-studio-pin") != nil || head.query["pin"] != nil
    if hasCredentialAttempt, let retryAfter = pinRateLimiter.recordFailure(for: bucket) {
      return Self.tooManyPinAttemptsResponse(retryAfter: retryAfter)
    }
    var r = HTTPResponse.error(401, "PIN required")
    r.headers["WWW-Authenticate"] = "X-Studio-Pin"
    return r
  }

  private static func tooManyPinAttemptsResponse(retryAfter: Int) -> HTTPResponse {
    var r = HTTPResponse.error(429, "Too many failed PIN attempts; retry in \(retryAfter)s")
    r.headers["Retry-After"] = String(retryAfter)
    return r
  }

  /// PIN check: header `X-Studio-Pin` or `?pin=` must equal `settings.lanPin`.
  public func pinAccepted(_ head: HTTPRequestHead) -> Bool {
    guard let pin = store.settings.lanPin?.nonBlank else { return true }
    let given = head.header("x-studio-pin") ?? head.query["pin"] ?? ""
    return Self.constantTimeEquals(given.trimmingCharacters(in: .whitespaces), pin)
  }

  private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8)
    let y = Array(b.utf8)
    var diff = UInt8(x.count == y.count ? 0 : 1)
    for i in 0..<max(x.count, y.count) {
      diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0)
    }
    return diff == 0
  }

  // MARK: Dispatch

  private func dispatch(_ route: LanRoute, _ req: HTTPRequest) async throws -> HTTPResponse {
    switch route {
    case .page:
      return .html(WebStudioPage.html(for: store.settings.language.resolved()))
    case .status:
      return .json(
        LanStatusDTO(
          app: "Play", platform: "iOS", version: appVersion, trackCount: store.tracks.count,
          playlistCount: store.playlists.count, pinRequired: store.settings.lanPin?.nonBlank != nil
        ))
    case .tracks:
      return try listTracks(req)
    case .track(let id):
      return .json(trackDTO(try requireTrack(id)))
    case .trackMetadata(let id):
      return try patchMetadata(id, req)
    case .trackMetadataReset(let id):
      _ = try requireTrack(id)
      guard let t = store.setOverride(trackID: id, nil) else { throw LanAPIError(404, "No track") }
      return .json(trackDTO(t))
    case .trackCandidates(let id):
      let track = try requireTrack(id)
      guard let provider = candidateProvider else {
        throw LanAPIError(
          503,
          L10n.t(.webErrMetadataLookupUnavailable, language: store.settings.language.resolved()))
      }
      return .json(await provider(track))
    case .trackCandidatesApply(let id):
      _ = try requireTrack(id)
      let candidate: MetadataCandidate
      do {
        candidate = try req.decodeJSON(MetadataCandidate.self)
      } catch {
        throw LanAPIError(400, "Invalid candidate JSON")
      }
      guard let t = store.setOverride(trackID: id, candidate.asOverride()) else {
        throw LanAPIError(404, "No track")
      }
      return .json(trackDTO(t))
    case .upload:
      return try await handleBufferedUpload(req)
    case .stream(let id):
      let track = try requireTrack(id)
      guard let url = fileResolver(track) else { throw LanAPIError(404, "File unavailable") }
      return .file(url, rangeHeader: req.header("range"))
    case .artwork(let id):
      let track = try requireTrack(id)
      guard let url = artworkResolver(track), HTTPResponse.fileSize(url) != nil else {
        throw LanAPIError(404, "No artwork")
      }
      var r = HTTPResponse.file(url, rangeHeader: nil)
      r.headers["Cache-Control"] = "private, max-age=300"
      return r
    case .playlists:
      if req.method == "POST" {
        let body = try jsonObject(req)
        let name = (body["name"].flatMap(Self.string)) ?? ""
        let isPractice = body["isPractice"].flatMap(Self.bool) ?? false
        let p = store.createPlaylist(name: name, isPractice: isPractice)
        return .json(playlistDTO(p), status: 201)
      }
      return .json(store.playlists.map(playlistDTO))
    case .playlist(let id):
      let uuid = try requirePlaylistID(id)
      if req.method == "DELETE" {
        guard store.deletePlaylist(id: uuid) else { throw LanAPIError(404, "No playlist") }
        return .json(LanOKDTO(ok: true))
      }
      return .json(playlistDTO(try requirePlaylist(uuid)))
    case .playlistRename(let id):
      let uuid = try requirePlaylistID(id)
      let body = try jsonObject(req)
      guard let name = body["name"].flatMap(Self.string)?.nonBlank else {
        throw LanAPIError(400, "Name required")
      }
      _ = try requirePlaylist(uuid)
      store.renamePlaylist(id: uuid, name: String(name.prefix(200)))
      return .json(playlistDTO(try requirePlaylist(uuid)))
    case .playlistPracticeMode(let id):
      let uuid = try requirePlaylistID(id)
      let body = try jsonObject(req)
      guard let flag = body["isPractice"].flatMap(Self.bool) else {
        throw LanAPIError(400, "isPractice (bool) required")
      }
      guard store.setPracticeMode(playlistID: uuid, isPractice: flag) else {
        throw LanAPIError(404, "No playlist")
      }
      return .json(playlistDTO(try requirePlaylist(uuid)))
    case .playlistItems(let id):
      let uuid = try requirePlaylistID(id)
      let body = try jsonObject(req)
      _ = try requirePlaylist(uuid)
      guard let trackID = body["trackID"].flatMap(Self.string)?.nonBlank else {
        throw LanAPIError(400, "trackID required")
      }
      _ = try requireTrack(trackID)
      var preset: PracticePreset?
      if let raw = body["preset"], !(raw is NSNull) {
        guard let dict = raw as? [String: Any] else { throw LanAPIError(400, "Bad preset") }
        preset = try Self.validatePreset(
          dict, base: nil, language: store.settings.language.resolved())
      }
      guard let item = store.addItem(playlistID: uuid, trackID: trackID, preset: preset) else {
        throw LanAPIError(404, "No playlist or track")
      }
      return .json(itemDTO(item), status: 201)
    case .playlistItem(let id, let itemID):
      let uuid = try requirePlaylistID(id)
      guard let item = UUID(uuidString: itemID) else { throw LanAPIError(404, "No item") }
      _ = try requirePlaylist(uuid)
      guard store.removeItem(playlistID: uuid, itemID: item) else {
        throw LanAPIError(404, "No item")
      }
      return .json(playlistDTO(try requirePlaylist(uuid)))
    case .playlistItemPreset(let id, let itemID):
      let uuid = try requirePlaylistID(id)
      guard let item = UUID(uuidString: itemID) else { throw LanAPIError(404, "No item") }
      let playlist = try requirePlaylist(uuid)
      guard let existing = playlist.items.first(where: { $0.id == item }) else {
        throw LanAPIError(404, "No item")
      }
      let raw = try jsonValue(req)
      var preset: PracticePreset?
      if !(raw is NSNull) {
        guard let dict = raw as? [String: Any] else { throw LanAPIError(400, "Bad preset") }
        preset = try Self.validatePreset(
          dict, base: existing.preset, language: store.settings.language.resolved())
      }
      _ = store.setItemPreset(playlistID: uuid, itemID: item, preset: preset)
      return .json(playlistDTO(try requirePlaylist(uuid)))
    case .playlistReorder(let id):
      let uuid = try requirePlaylistID(id)
      let body = try jsonObject(req)
      guard let raw = body["itemIDs"] as? [Any] else {
        throw LanAPIError(400, "itemIDs array required")
      }
      var ids: [UUID] = []
      for v in raw {
        guard let s = v as? String, let u = UUID(uuidString: s) else {
          throw LanAPIError(400, "Bad item id")
        }
        ids.append(u)
      }
      guard store.reorderItems(playlistID: uuid, itemIDs: ids) else {
        throw LanAPIError(404, "No playlist")
      }
      return .json(playlistDTO(try requirePlaylist(uuid)))
    case .practiceAll:
      return .json(LanPracticeAllDTO(presets: store.allPresets, bookmarks: store.allBookmarks))
    case .practice(let trackID):
      _ = try requireTrack(trackID)
      if req.method == "POST" {
        let body = try jsonObject(req)
        let preset = try Self.validatePreset(
          body, base: store.preset(trackID: trackID),
          language: store.settings.language.resolved())
        store.setPreset(trackID: trackID, preset)
      }
      return .json(practiceDTO(trackID))
    case .practiceBookmarks(let trackID):
      _ = try requireTrack(trackID)
      if req.method == "GET" { return .json(store.bookmarks(trackID: trackID)) }
      let body = try jsonObject(req)
      let label =
        body["label"].flatMap(Self.string)?.nonBlank.map { String($0.prefix(80)) }
        ?? L10n.t(.webDefaultCueLabel, language: store.settings.language.resolved())
      guard let a = body["aMs"].flatMap(Self.int64), a >= 0 else {
        throw LanAPIError(400, "aMs (>= 0) required")
      }
      var b: Int64?
      if let raw = body["bMs"], !(raw is NSNull) {
        guard let v = Self.int64(raw), v > a else { throw LanAPIError(400, "bMs must be > aMs") }
        b = v
      }
      let bm = PracticeBookmark(trackID: trackID, label: label, aMs: a, bMs: b)
      store.addBookmark(bm)
      return .json(bm, status: 201)
    case .practiceBookmark(let trackID, let bookmarkID):
      guard let uuid = UUID(uuidString: bookmarkID),
        store.bookmarks(trackID: trackID).contains(where: { $0.id == uuid })
      else { throw LanAPIError(404, "No bookmark") }
      store.deleteBookmark(id: uuid)
      return .json(LanOKDTO(ok: true))
    case .tonePresets:
      guard let toneStore else { throw LanAPIError(503, "Tone store unavailable") }
      let embed = req.query["embed"] == "1" || req.query["embed"]?.lowercased() == "true"
      let data = try ToneInterchange.exportPresetsJSON(
        presets: toneStore.presets, store: toneStore, embedCustomAssets: embed)
      return HTTPResponse(
        status: 200,
        headers: [
          "Content-Type": "application/json; charset=utf-8",
          "Content-Disposition": "attachment; filename=\"play_presets.playtone\"",
        ],
        body: .data(data))
    case .tonePresetsImport:
      guard let toneStore else { throw LanAPIError(503, "Tone store unavailable") }
      let overwrite =
        req.query["overwrite"] == "1" || req.query["overwrite"]?.lowercased() == "true"
      let selectFirst = req.query["select"] == "1" || req.query["select"]?.lowercased() == "true"
      let report: PlayToneImportReport
      do {
        report = try ToneInterchange.importPresetsJSON(
          req.body, into: toneStore,
          conflictPolicy: overwrite ? .overwriteCustom : .keepBoth)
      } catch {
        throw LanAPIError(400, "Invalid .playtone.json: \(error.localizedDescription)")
      }
      let selectID = selectFirst ? report.importedPresets.first?.id : nil
      if let cb = onTonePresetsImported { await cb(selectID) }
      struct Resp: Codable {
        let ok: Bool
        let importedCount: Int
        let importedAssetsCount: Int
        let presetIDs: [String]
        let unresolvedTone3000Count: Int
      }
      return .json(
        Resp(
          ok: true,
          importedCount: report.importedPresets.count,
          importedAssetsCount: report.importedAssetsCount,
          presetIDs: report.importedPresets.map { $0.id.uuidString },
          unresolvedTone3000Count: report.unresolvedTone3000Refs.count
        ), status: 201)
    case .toneArrangements:
      guard let toneStore else { throw LanAPIError(503, "Tone store unavailable") }
      let list: [SongToneArrangement]
      if let tid = req.query["trackId"]?.nonBlank {
        list = toneStore.arrangement(forTrackID: tid).map { [$0] } ?? []
      } else {
        list = toneStore.arrangements
      }
      let data = try ToneInterchange.exportArrangementsJSON(arrangements: list)
      return HTTPResponse(
        status: 200,
        headers: [
          "Content-Type": "application/json; charset=utf-8",
          "Content-Disposition": "attachment; filename=\"play_arrangements.playarr\"",
        ],
        body: .data(data))
    case .toneArrangementsImport:
      guard let toneStore else { throw LanAPIError(503, "Tone store unavailable") }
      let targetTrackID = req.query["trackId"]?.nonBlank
      let report: PlayArrangementImportReport
      do {
        report = try ToneInterchange.importArrangementsJSON(
          req.body, into: toneStore, tracks: store.tracks, targetTrackID: targetTrackID,
          forceTargetTrack: targetTrackID != nil)
      } catch {
        throw LanAPIError(400, "Invalid .playarr.json: \(error.localizedDescription)")
      }
      let trackIDs = report.importedArrangements.map(\.trackID)
      if let cb = onToneArrangementsImported { await cb(trackIDs) }
      struct Resp: Codable {
        let ok: Bool
        let importedCount: Int
        let trackIDs: [String]
        let unmatchedTrackTitles: [String]
      }
      return .json(
        Resp(
          ok: true,
          importedCount: report.importedArrangements.count,
          trackIDs: trackIDs,
          unmatchedTrackTitles: report.unmatchedTrackTitles
        ), status: 201)
    case .notFound, .methodNotAllowed:
      throw LanAPIError(404, "Not found")
    }
  }

  // MARK: Tracks

  private func listTracks(_ req: HTTPRequest) throws -> HTTPResponse {
    var list = store.tracks
    if let kindRaw = req.query["kind"]?.nonBlank {
      guard let kind = MediaKind(rawValue: kindRaw.lowercased()) else {
        throw LanAPIError(400, "kind must be audio or video")
      }
      list = list.filter { $0.kind == kind }
    }
    if let q = req.query["q"]?.nonBlank { list = LibraryIndex.search(list, query: q) }
    if let sortRaw = req.query["sort"]?.nonBlank {
      guard let order = TrackSortOrder(rawValue: sortRaw) else {
        throw LanAPIError(400, "Unknown sort \(sortRaw)")
      }
      if order != .title { list = LibraryIndex.sorted(list, by: order) }
    }
    return .json(list.map { trackDTO($0) })
  }

  private func patchMetadata(_ id: String, _ req: HTTPRequest) throws -> HTTPResponse {
    _ = try requireTrack(id)
    let body = try jsonObject(req)
    var patch = TagOverride()
    var touched = false
    func str(_ key: String) throws -> String? {
      guard let raw = body[key] else { return nil }
      touched = true
      if raw is NSNull { return "" }
      guard let s = Self.string(raw) else { throw LanAPIError(400, "\(key) must be a string") }
      return String(s.prefix(500))
    }
    func int(_ key: String) throws -> Int? {
      guard let raw = body[key] else { return nil }
      touched = true
      if raw is NSNull { return 0 }
      if let s = raw as? String, s.nonBlank == nil { return 0 }
      guard let v = Self.int64(raw), v >= 0, v < 100_000 else {
        throw LanAPIError(400, "\(key) must be a non-negative integer")
      }
      return Int(v)
    }
    patch.title = try str("title")
    patch.artist = try str("artist")
    patch.album = try str("album")
    patch.albumArtist = try str("albumArtist")
    patch.genre = try str("genre")
    patch.coverURL = try str("coverURL")
    patch.year = try int("year")
    patch.trackNumber = try int("trackNumber")
    var bpmChange: Double??
    if let raw = body["bpm"] {
      if raw is NSNull {
        bpmChange = .some(nil)
      } else if let s = raw as? String, s.nonBlank == nil {
        bpmChange = .some(nil)
      } else if let v = Self.double(raw), v.isFinite {
        guard v == 0 || (v >= 20 && v <= 400) else {
          throw LanAPIError(400, "bpm must be within 20...400")
        }
        bpmChange = .some(v == 0 ? nil : v)
      } else {
        throw LanAPIError(400, "bpm must be a number")
      }
    }
    if touched { store.mergeOverride(trackID: id, patch: patch) }
    if let change = bpmChange {
      store.setBPM(trackID: id, bpm: change, source: change == nil ? nil : .manual)
    }
    return .json(trackDTO(try requireTrack(id)))
  }

  private func trackDTO(_ t: Track) -> LanTrackDTO { LanTrackDTO(t) }

  private func requireTrack(_ id: String) throws -> Track {
    guard let t = store.track(id: id) else { throw LanAPIError(404, "No track \(id)") }
    return t
  }

  // MARK: Playlists

  private func requirePlaylistID(_ id: String) throws -> UUID {
    guard let u = UUID(uuidString: id) else { throw LanAPIError(404, "No playlist \(id)") }
    return u
  }

  private func requirePlaylist(_ id: UUID) throws -> Playlist {
    guard let p = store.playlist(id: id) else { throw LanAPIError(404, "No playlist") }
    return p
  }

  private func itemDTO(_ item: PlaylistItem) -> LanPlaylistItemDTO {
    let t = store.track(id: item.trackID)
    return LanPlaylistItemDTO(
      id: item.id.uuidString, trackID: item.trackID, preset: item.preset,
      title: t?.displayTitle
        ?? L10n.t(.webMissingTrack, language: store.settings.language.resolved()),
      artist: t?.displayArtist ?? "",
      durationMs: t?.durationMs ?? 0, missing: t == nil)
  }

  private func playlistDTO(_ p: Playlist) -> LanPlaylistDTO {
    LanPlaylistDTO(
      id: p.id.uuidString, name: p.name, isPractice: p.isPractice, createdAt: p.createdAt,
      updatedAt: p.updatedAt, items: p.items.map(itemDTO))
  }

  // MARK: Practice

  private func practiceDTO(_ trackID: String) -> LanPracticeDTO {
    LanPracticeDTO(
      trackID: trackID, preset: store.preset(trackID: trackID),
      bookmarks: store.bookmarks(trackID: trackID))
  }

  /// Validates a (partial) preset JSON object merged over `base`. Absent keys
  /// keep the base value, `null` clears optional loop markers. Speed is
  /// clamped to 0.25…2.5, pitch to −12…+12, targetRepeats to 0…999. When both
  /// loop markers are set B must exceed A by ≥ 200 ms; an enabled loop needs
  /// both markers. Violations throw 400.
  public static func validatePreset(
    _ dict: [String: Any], base: PracticePreset?,
    language: ResolvedLanguage = L10n.resolvedLanguage
  ) throws
    -> PracticePreset
  {
    var p = base ?? PracticePreset()
    if let raw = dict["speed"], !(raw is NSNull) {
      guard let v = double(raw), v.isFinite, v > 0 else {
        throw LanAPIError(400, "speed must be a positive number")
      }
      p.speed = min(2.5, max(0.25, v))
    }
    if let raw = dict["pitchSemitones"] ?? dict["pitch"], !(raw is NSNull) {
      guard let v = double(raw), v.isFinite else {
        throw LanAPIError(400, "pitchSemitones must be a number")
      }
      p.pitchSemitones = min(12, max(-12, v))
    }
    for key in ["loopAMs", "loopBMs"] {
      guard let raw = dict[key] else { continue }
      var value: Int64?
      if !(raw is NSNull) {
        guard let v = int64(raw), v >= 0 else { throw LanAPIError(400, "\(key) must be >= 0") }
        value = v
      }
      if key == "loopAMs" { p.loopAMs = value } else { p.loopBMs = value }
    }
    if let raw = dict["loopEnabled"], !(raw is NSNull) {
      guard let v = bool(raw) else { throw LanAPIError(400, "loopEnabled must be a bool") }
      p.loopEnabled = v
    }
    if let raw = dict["targetRepeats"], !(raw is NSNull) {
      guard let v = int64(raw) else { throw LanAPIError(400, "targetRepeats must be an integer") }
      p.targetRepeats = Int(min(999, max(0, v)))
    }
    if let a = p.loopAMs, let b = p.loopBMs {
      guard b > a else { throw LanAPIError(400, L10n.t(.webErrLoopOrder, language: language)) }
      guard b - a >= 200 else {
        throw LanAPIError(400, L10n.t(.webErrLoopTooShort, language: language))
      }
    }
    if p.loopEnabled && (p.loopAMs == nil || p.loopBMs == nil) {
      throw LanAPIError(400, L10n.t(.webErrLoopNeedsAB, language: language))
    }
    return p
  }

  // MARK: Uploads

  /// Sanitizes a client-supplied upload file name: strips directories, `..`,
  /// NUL / control characters and leading dots; keeps only supported
  /// audio/video extensions. Throws 400 (unusable name) or 415 (type).
  public static func sanitizeUploadFileName(
    _ raw: String, language: ResolvedLanguage = L10n.resolvedLanguage
  ) throws -> String {
    var name = raw.replacingOccurrences(of: "\\", with: "/")
    if let last = name.split(separator: "/", omittingEmptySubsequences: true).last {
      name = String(last)
    } else {
      name = ""
    }
    name = String(
      String.UnicodeScalarView(
        name.unicodeScalars.filter {
          $0.value >= 0x20 && $0.value != 0x7F && !(0x80...0x9F).contains($0.value)
            && !":*?\"<>|".unicodeScalars.contains($0)
        }))
    while name.contains("..") { name = name.replacingOccurrences(of: "..", with: ".") }
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    while name.hasPrefix(".") { name.removeFirst() }
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let ext = (name as NSString).pathExtension.lowercased()
    var stem = (name as NSString).deletingPathExtension
    guard !ext.isEmpty, allowedUploadExtensions.contains(ext) else {
      if name.isEmpty { throw LanAPIError(400, "Bad file name") }
      throw LanAPIError(415, L10n.f(.webErrUnsupportedFileType, language: language, ext))
    }
    stem = stem.trimmingCharacters(in: .whitespaces)
    if stem.isEmpty { stem = "upload" }
    if stem.utf8.count > 180 {
      var cut = ""
      for ch in stem {
        if cut.utf8.count + String(ch).utf8.count > 180 { break }
        cut.append(ch)
      }
      stem = cut
    }
    return stem + "." + ext
  }

  /// Starts a streamed upload: returns a staging file (inside
  /// `uploadsDirectory/.incoming/<uuid>/<sanitized name>`) and an open handle.
  /// Write the body, close the handle, then call `finishStreamingUpload(url:)`
  /// (or `abortStreamingUpload(url:)` on failure).
  public func beginStreamingUpload(name: String) throws -> (URL, FileHandle) {
    let clean = try Self.sanitizeUploadFileName(
      name, language: store.settings.language.resolved())
    let fm = FileManager.default
    let dir = uploadsDirectory.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      let url = dir.appendingPathComponent(clean)
      guard fm.createFile(atPath: url.path, contents: nil) else {
        throw LanAPIError(500, "Cannot create upload file")
      }
      return (url, try FileHandle(forWritingTo: url))
    } catch let e as LanAPIError {
      throw e
    } catch {
      throw LanAPIError(500, "Cannot create upload file: \(error.localizedDescription)")
    }
  }

  /// Moves a completed staging file to a unique name in `uploadsDirectory`,
  /// notifies `onUploadCompleted` and returns `201 {file, track?, files}`.
  public func finishStreamingUpload(url: URL) async -> HTTPResponse {
    do {
      let result = try await commitStaged(url)
      return .json(
        LanUploadResponseDTO(file: result.file, track: result.track, files: [result]), status: 201)
    } catch let e as LanAPIError {
      return .error(e.status, e.message)
    } catch {
      return .error(500, error.localizedDescription)
    }
  }

  /// Deletes a staging file (client disconnected / write failed).
  public func abortStreamingUpload(url: URL) {
    let fm = FileManager.default
    try? fm.removeItem(at: url)
    try? fm.removeItem(at: url.deletingLastPathComponent())
  }

  private func commitStaged(_ staged: URL) async throws -> LanUploadResultDTO {
    let final = try moveToUniqueDestination(staged)
    try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
    let track = await onUploadCompleted(final)
    return LanUploadResultDTO(file: final.lastPathComponent, track: track.map { LanTrackDTO($0) })
  }

  /// Picks `name.ext`, `name (1).ext`, … and moves atomically under the lock.
  private func moveToUniqueDestination(_ staged: URL) throws -> URL {
    let fm = FileManager.default
    let name = staged.lastPathComponent
    let ext = (name as NSString).pathExtension
    let stem = (name as NSString).deletingPathExtension
    return try withLock { () throws -> URL in
      do {
        try fm.createDirectory(at: uploadsDirectory, withIntermediateDirectories: true)
      } catch {
        throw LanAPIError(500, "Cannot create uploads directory")
      }
      var n = 0
      while n < 10_000 {
        let candidate = n == 0 ? name : "\(stem) (\(n)).\(ext)"
        let dest = uploadsDirectory.appendingPathComponent(candidate)
        if !fm.fileExists(atPath: dest.path) {
          do {
            try fm.moveItem(at: staged, to: dest)
            return dest
          } catch {
            if fm.fileExists(atPath: dest.path) {
              n += 1
              continue
            }
            throw LanAPIError(500, "Cannot store upload: \(error.localizedDescription)")
          }
        }
        n += 1
      }
      throw LanAPIError(
        409, L10n.f(.webErrTooManyFiles, language: store.settings.language.resolved(), name))
    }
  }

  private func handleBufferedUpload(_ req: HTTPRequest) async throws -> HTTPResponse {
    var files: [(name: String, data: Data)] = []
    if req.mediaType?.hasPrefix("multipart/") == true {
      guard let boundary = MultipartParser.boundary(fromContentType: req.header("content-type")),
        let parts = MultipartParser.parse(req.body, boundary: boundary)
      else { throw LanAPIError(400, "Malformed multipart body") }
      for part in parts {
        if let fn = part.filename?.nonBlank { files.append((fn, part.data)) }
      }
      guard !files.isEmpty else { throw LanAPIError(400, "No file part") }
    } else {
      guard let name = uploadName(req.head) else { throw LanAPIError(400, "Missing ?name=") }
      guard !req.body.isEmpty else { throw LanAPIError(400, "Empty upload") }
      files.append((name, req.body))
    }
    // Validate every name first so a bad file rejects the whole request.
    for f in files {
      _ = try Self.sanitizeUploadFileName(
        f.name, language: store.settings.language.resolved())
    }
    var results: [LanUploadResultDTO] = []
    for f in files {
      let (url, handle) = try beginStreamingUpload(name: f.name)
      do {
        try handle.write(contentsOf: f.data)
        try handle.close()
      } catch {
        try? handle.close()
        abortStreamingUpload(url: url)
        throw LanAPIError(500, "Write failed: \(error.localizedDescription)")
      }
      results.append(try await commitStaged(url))
    }
    return .json(
      LanUploadResponseDTO(file: results[0].file, track: results[0].track, files: results),
      status: 201)
  }

  // MARK: JSON helpers

  private func jsonValue(_ req: HTTPRequest) throws -> Any {
    guard !req.body.isEmpty else { throw LanAPIError(400, "JSON body required") }
    do {
      return try JSONSerialization.jsonObject(with: req.body, options: [.fragmentsAllowed])
    } catch {
      throw LanAPIError(400, "Invalid JSON")
    }
  }

  private func jsonObject(_ req: HTTPRequest) throws -> [String: Any] {
    guard let dict = try jsonValue(req) as? [String: Any] else {
      throw LanAPIError(400, "JSON object expected")
    }
    return dict
  }

  static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

  static func string(_ v: Any) -> String? {
    if let s = v as? String { return s }
    if let n = v as? NSNumber, !isBool(n) { return n.stringValue }
    return nil
  }

  static func double(_ v: Any) -> Double? {
    if let n = v as? NSNumber, !isBool(n) { return n.doubleValue }
    if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
    return nil
  }

  static func int64(_ v: Any) -> Int64? {
    guard let d = double(v), d.isFinite, d.rounded() == d, abs(d) < 9e15 else { return nil }
    return Int64(d)
  }

  static func bool(_ v: Any) -> Bool? {
    if let n = v as? NSNumber { return n.boolValue }
    if let s = v as? String {
      switch s.lowercased() {
      case "true", "1", "yes", "on": return true
      case "false", "0", "no", "off": return false
      default: return nil
      }
    }
    return nil
  }

  private func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}

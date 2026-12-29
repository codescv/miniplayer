// TONE3000 REST API v1 + OAuth 2.0 PKCE (S256) client with Keychain credential storage.
//
// Strictly follows TONE3000 terms:
// - Uses client-safe Publishable Key (`t3k_pub_...`) stored locally in iOS Keychain (never
//   hardcoded in source code).
// - Supports both official Select Flow (`prompt=select_tone`) and Full REST browsing
//   (trending, latest, favorites, downloaded, search).
// - Downloads individual model binaries (`model_url`) strictly on explicit user tap.

import CryptoKit
import Foundation
import Security

// MARK: - Secret Store Abstraction (Keychain on device, in-memory double in hostless unit tests)

public protocol ToneSecretStoring: Sendable {
  func read(key: String) -> String?
  func write(key: String, value: String) -> Bool
  func delete(key: String)
}

public final class KeychainToneSecretStore: ToneSecretStoring, @unchecked Sendable {
  private let service: String

  public init(service: String = (Bundle.main.bundleIdentifier ?? "com.miniplayer.app") + ".tone3000") {
    self.service = service
  }

  public func read(key: String) -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: key,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  @discardableResult
  public func write(key: String, value: String) -> Bool {
    guard let data = value.data(using: .utf8) else { return false }
    delete(key: key)
    let attrs: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: key,
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
  }

  public func delete(key: String) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: key,
    ]
    SecItemDelete(query as CFDictionary)
  }
}

public final class InMemoryToneSecretStore: ToneSecretStoring, @unchecked Sendable {
  private let lock = NSLock()
  private var dict: [String: String] = [:]

  public init() {}

  public func read(key: String) -> String? {
    lock.lock()
    defer { lock.unlock() }
    return dict[key]
  }

  @discardableResult
  public func write(key: String, value: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    dict[key] = value
    return true
  }

  public func delete(key: String) {
    lock.lock()
    defer { lock.unlock() }
    dict.removeValue(forKey: key)
  }
}

// MARK: - PKCE & OAuth Types

public struct Tone3000PKCEPair: Equatable, Sendable {
  public let verifier: String
  public let challenge: String
  public let state: String

  public init(verifier: String, challenge: String, state: String) {
    self.verifier = verifier
    self.challenge = challenge
    self.state = state
  }

  public static func generate() -> Tone3000PKCEPair {
    let verifier = randomBase64URL(byteCount: 32)
    let challenge = sha256Base64URL(verifier)
    let state = randomBase64URL(byteCount: 16)
    return Tone3000PKCEPair(verifier: verifier, challenge: challenge, state: state)
  }

  public static func sha256Base64URL(_ input: String) -> String {
    let digest = SHA256.hash(data: Data(input.utf8))
    return base64URL(Data(digest))
  }

  public static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func randomBase64URL(byteCount: Int) -> String {
    var bytes = [UInt8](repeating: 0, count: byteCount)
    _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
    return base64URL(Data(bytes))
  }
}

public struct Tone3000CallbackResult: Equatable, Sendable {
  public let code: String
  public let state: String?
  public let selectedToneID: String?
}

public enum Tone3000Feed: String, CaseIterable, Sendable {
  case trending
  case latest
  case favorited
  case downloaded
}

public enum Tone3000GearFilter: String, CaseIterable, Sendable {
  case all
  case amp
  case fullRig = "amp-cab"
  case pedal
  case ir
}

public struct Tone3000ToneSummary: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: String
  public let creator: String
  public let gear: String
  public let description: String
  public let downloadsCount: Int
  public let favoritesCount: Int
  public let isIR: Bool
  public let isFullRig: Bool
  public let isPedal: Bool
  public let modelsCount: Int
  public let images: [String]
  public let creatorAvatarURL: URL?

  public init(
    id: String, title: String, creator: String, gear: String, description: String,
    downloadsCount: Int, favoritesCount: Int, isIR: Bool, isFullRig: Bool, isPedal: Bool,
    modelsCount: Int, images: [String] = [], creatorAvatarURL: URL? = nil
  ) {
    self.id = id
    self.title = title
    self.creator = creator
    self.gear = gear
    self.description = description
    self.downloadsCount = downloadsCount
    self.favoritesCount = favoritesCount
    self.isIR = isIR
    self.isFullRig = isFullRig
    self.isPedal = isPedal
    self.modelsCount = modelsCount
    self.images = images
    self.creatorAvatarURL = creatorAvatarURL
  }

  public var primaryImageURL: URL? {
    images.compactMap { URL(string: $0) }.first { Tone3000Client.isAllowedHttpsURL($0) }
  }

  public var inferredKind: ToneAssetKind {
    if isIR { return .ir }
    if isPedal { return .pedal }
    if isFullRig { return .fullRig }
    return .amp
  }
}

public struct Tone3000ModelVariant: Identifiable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let sizeLabel: String
  public let architecture: String
  public let modelURL: URL
  public let fileExtension: String
}

public enum Tone3000Error: Error, LocalizedError, Equatable {
  case missingPublishableKey
  case notAuthenticated
  case invalidCallback(String)
  case stateMismatch
  case httpError(Int, String)
  case decodingError(String)

  public var errorDescription: String? {
    switch self {
    case .missingPublishableKey:
      return "Missing TONE3000 Publishable Key (t3k_pub_...)."
    case .notAuthenticated:
      return "Please sign in to TONE3000 first."
    case .invalidCallback(let detail):
      return "Invalid OAuth callback: \(detail)"
    case .stateMismatch:
      return "OAuth state mismatch — please try signing in again."
    case .httpError(let code, let body):
      return "TONE3000 HTTP \(code): \(body.prefix(160))"
    case .decodingError(let detail):
      return "Unexpected TONE3000 response: \(detail)"
    }
  }
}

// MARK: - Client

public final class Tone3000Client: @unchecked Sendable {
  public static let baseURL = URL(string: "https://www.tone3000.com")!
  public static let redirectURI = "miniplayer://oauth/tone3000"
  public static let callbackScheme = "miniplayer"

  private static let keyPublishable = "publishable_key"
  private static let keyAccessToken = "access_token"
  private static let keyRefreshToken = "refresh_token"
  private static let keyExpiresAt = "expires_at"

  private let secrets: ToneSecretStoring
  private let session: URLSession
  private let refreshLock = NSLock()
  private var authGeneration: UInt64 = 0
  private var signOutGeneration: UInt64 = 0
  private var nextRefreshID: UInt64 = 0
  private var inFlightRefresh: (id: UInt64, generation: UInt64, task: Task<String, Error>)?

  private struct ParsedTokenPayload: Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Double?
  }

  private static func sanitizedRedirectRequest(_ request: URLRequest) -> URLRequest? {
    guard let url = request.url, isAllowedHttpsURL(url) else {
      return nil
    }
    var sanitized = request
    // Never forward Authorization bearer tokens to third-party CDN hosts on redirect.
    if !isTrustedTone3000Host(url) {
      sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
    }
    return sanitized
  }

  private static func sizeLimitMessage(maxBytes: Int) -> String {
    if maxBytes >= 1024 * 1024 && maxBytes % (1024 * 1024) == 0 {
      return "Response exceeds \(maxBytes / (1024 * 1024)) MB limit"
    }
    return "Response exceeds \(maxBytes) bytes limit"
  }

  private final class HttpsOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(Tone3000Client.sanitizedRedirectRequest(request))
    }
  }

  private final class BoundedDownloadTaskDelegate: NSObject, URLSessionDataDelegate,
    @unchecked Sendable
  {
    private let maxBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private weak var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Data, Error>?
    private var finished = false
    private var cancelled = false

    init(maxBytes: Int) {
      self.maxBytes = max(0, maxBytes)
    }

    func start(task: URLSessionDataTask, continuation: CheckedContinuation<Data, Error>) {
      let alreadyCancelled: Bool = lock.withLock {
        if cancelled || finished {
          finished = true
          return true
        }
        self.task = task
        self.continuation = continuation
        task.delegate = self
        return false
      }
      if alreadyCancelled {
        continuation.resume(throwing: CancellationError())
      } else {
        task.resume()
      }
    }

    func cancel() {
      let pending: (URLSessionTask?, CheckedContinuation<Data, Error>?) = lock.withLock {
        cancelled = true
        guard !finished else { return (nil, nil) }
        finished = true
        let activeTask = task
        let activeContinuation = continuation
        task = nil
        continuation = nil
        buffer = Data()
        return (activeTask, activeContinuation)
      }
      pending.0?.cancel()
      pending.1?.resume(throwing: CancellationError())
    }

    private func finish(
      with result: Result<Data, Error>,
      taskToCancel: URLSessionTask?,
      shouldCancelTask: Bool
    ) {
      let pending: (URLSessionTask?, CheckedContinuation<Data, Error>?) = lock.withLock {
        guard !finished else { return (nil, nil) }
        finished = true
        let activeTask = task ?? taskToCancel
        let activeContinuation = continuation
        task = nil
        continuation = nil
        buffer = Data()
        return (activeTask, activeContinuation)
      }
      if shouldCancelTask {
        pending.0?.cancel()
      }
      pending.1?.resume(with: result)
    }

    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      if let sanitized = Tone3000Client.sanitizedRedirectRequest(request) {
        completionHandler(sanitized)
      } else {
        completionHandler(nil)
        finish(
          with: .failure(Tone3000Error.invalidCallback("Redirected to non-HTTPS URL")),
          taskToCancel: task,
          shouldCancelTask: true)
      }
    }

    func urlSession(
      _ session: URLSession,
      dataTask: URLSessionDataTask,
      didReceive response: URLResponse,
      completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
      guard let http = response as? HTTPURLResponse else {
        finish(
          with: .failure(Tone3000Error.httpError(0, "Non-HTTP response")),
          taskToCancel: dataTask,
          shouldCancelTask: false)
        completionHandler(.cancel)
        return
      }
      if let finalURL = http.url, !Tone3000Client.isAllowedHttpsURL(finalURL) {
        finish(
          with: .failure(Tone3000Error.invalidCallback("Redirected to non-HTTPS URL")),
          taskToCancel: dataTask,
          shouldCancelTask: false)
        completionHandler(.cancel)
        return
      }
      guard (200..<300).contains(http.statusCode) else {
        finish(
          with: .failure(Tone3000Error.httpError(http.statusCode, "Download failed")),
          taskToCancel: dataTask,
          shouldCancelTask: false)
        completionHandler(.cancel)
        return
      }
      if http.expectedContentLength > Int64(maxBytes) {
        finish(
          with: .failure(
            Tone3000Error.decodingError(Tone3000Client.sizeLimitMessage(maxBytes: maxBytes))),
          taskToCancel: dataTask,
          shouldCancelTask: false)
        completionHandler(.cancel)
        return
      }
      let shouldAllow: Bool = lock.withLock {
        guard !finished else { return false }
        if http.expectedContentLength > 0 {
          buffer.reserveCapacity(min(maxBytes, Int(http.expectedContentLength)))
        }
        return true
      }
      completionHandler(shouldAllow ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      let overflowed: Bool = lock.withLock {
        guard !finished else { return false }
        if data.count > maxBytes - buffer.count {
          return true
        }
        buffer.append(data)
        return false
      }
      if overflowed {
        finish(
          with: .failure(
            Tone3000Error.decodingError(Tone3000Client.sizeLimitMessage(maxBytes: maxBytes))),
          taskToCancel: dataTask,
          shouldCancelTask: true)
      }
    }

    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      didCompleteWithError error: Error?
    ) {
      let outcome: (CheckedContinuation<Data, Error>?, Result<Data, Error>) = lock.withLock {
        guard !finished else { return (nil, .success(Data())) }
        finished = true
        let activeContinuation = continuation
        let completedData = buffer
        self.task = nil
        self.continuation = nil
        self.buffer = Data()
        if let error {
          let reported: Error = cancelled ? CancellationError() : error
          return (activeContinuation, .failure(reported))
        }
        return (activeContinuation, .success(completedData))
      }
      if let continuation = outcome.0 {
        continuation.resume(with: outcome.1)
      }
    }
  }

  private static let defaultSafeSession: URLSession = {
    let cfg = URLSessionConfiguration.default
    return URLSession(configuration: cfg, delegate: HttpsOnlyRedirectDelegate(), delegateQueue: nil)
  }()

  public init(
    secrets: ToneSecretStoring = KeychainToneSecretStore(),
    session: URLSession? = nil
  ) {
    self.secrets = secrets
    self.session = session ?? Self.defaultSafeSession
  }

  // MARK: - Stored Credentials

  public var publishableKey: String {
    get { secrets.read(key: Self.keyPublishable) ?? "" }
    set {
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        secrets.delete(key: Self.keyPublishable)
      } else {
        _ = secrets.write(key: Self.keyPublishable, value: trimmed)
      }
    }
  }

  public var isSignedIn: Bool {
    refreshLock.withLock {
      guard let token = secrets.read(key: Self.keyAccessToken), !token.isEmpty else { return false }
      return true
    }
  }

  public func signOut() {
    let staleTask: Task<String, Error>? = refreshLock.withLock {
      authGeneration &+= 1
      signOutGeneration &+= 1
      let active = inFlightRefresh?.task
      inFlightRefresh = nil
      deleteAuthTokensLocked()
      return active
    }
    staleTask?.cancel()
  }

  private func deleteAuthTokensLocked() {
    secrets.delete(key: Self.keyAccessToken)
    secrets.delete(key: Self.keyRefreshToken)
    secrets.delete(key: Self.keyExpiresAt)
  }

  // MARK: - OAuth 2.0 PKCE URLs & Parsing

  public func buildAuthorizeURL(
    pkce: Tone3000PKCEPair,
    selectToneFlow: Bool = false,
    format: String = "nam"
  ) throws -> URL {
    let clientID = publishableKey
    guard !clientID.isEmpty else { throw Tone3000Error.missingPublishableKey }

    var comps = URLComponents(
      url: Self.baseURL.appendingPathComponent("api/v1/oauth/authorize"),
      resolvingAgainstBaseURL: false)!
    var items: [URLQueryItem] = [
      URLQueryItem(name: "client_id", value: clientID),
      URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "code_challenge", value: pkce.challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "state", value: pkce.state),
    ]
    if selectToneFlow {
      items.append(URLQueryItem(name: "prompt", value: "select_tone"))
      items.append(URLQueryItem(name: "format", value: format))
    }
    comps.queryItems = items
    guard let url = comps.url else { throw Tone3000Error.invalidCallback("Failed to build URL") }
    return url
  }

  public static func parseCallbackURL(_ url: URL, expectedState: String) throws
    -> Tone3000CallbackResult
  {
    guard url.scheme?.lowercased() == Self.callbackScheme else {
      throw Tone3000Error.invalidCallback("Unexpected callback URL scheme")
    }
    guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      throw Tone3000Error.invalidCallback("Malformed URL")
    }
    var query: [String: String] = [:]
    for item in comps.queryItems ?? [] {
      if (item.name == "code" || item.name == "state") && query[item.name] != nil {
        throw Tone3000Error.invalidCallback("Duplicate \(item.name) parameter")
      }
      query[item.name] = item.value ?? ""
    }
    if let err = query["error"], !err.isEmpty {
      let desc = query["error_description"] ?? err
      throw Tone3000Error.invalidCallback(desc)
    }
    guard let gotState = query["state"], !gotState.isEmpty, gotState == expectedState else {
      throw Tone3000Error.stateMismatch
    }
    guard let code = query["code"], !code.isEmpty else {
      throw Tone3000Error.invalidCallback("Missing authorization code")
    }
    let toneID = query["tone_id"].flatMap { Self.isValidToneID($0) ? $0 : nil }
    return Tone3000CallbackResult(code: code, state: gotState, selectedToneID: toneID)
  }

  /// Encodes key-value pairs as `application/x-www-form-urlencoded` per RFC 3986 (strict ASCII
  /// unreserved set `[A-Za-z0-9-._~]`) & OAuth 2.0 spec.
  public static func formURLEncoded(_ pairs: [(String, String)]) -> Data {
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    let encoded = pairs.map { key, value in
      let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
      let ev = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
      return "\(ek)=\(ev)"
    }.joined(separator: "&")
    return Data(encoded.utf8)
  }

  public func exchangeCodeForToken(code: String, pkce: Tone3000PKCEPair) async throws {
    let (clientID, startSignOutGen): (String, UInt64) = try refreshLock.withLock {
      let id = secrets.read(key: Self.keyPublishable) ?? ""
      guard !id.isEmpty else { throw Tone3000Error.missingPublishableKey }
      return (id, signOutGeneration)
    }

    var req = URLRequest(url: Self.baseURL.appendingPathComponent("api/v1/oauth/token"))
    req.httpMethod = "POST"
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.setValue("MiniPlayer-iOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")

    req.httpBody = Self.formURLEncoded([
      ("grant_type", "authorization_code"),
      ("client_id", clientID),
      ("code", code),
      ("redirect_uri", Self.redirectURI),
      ("code_verifier", pkce.verifier),
    ])

    let (data, resp) = try await session.data(for: req)
    try Self.validateHTTP(resp, data: data)
    let parsed = try Self.parseTokenPayload(data)
    let staleTask: Task<String, Error>? = try refreshLock.withLock {
      guard signOutGeneration == startSignOutGen else {
        throw CancellationError()
      }
      authGeneration &+= 1
      let active = inFlightRefresh?.task
      inFlightRefresh = nil
      writeTokenPayloadLocked(parsed, replaceExisting: true)
      return active
    }
    staleTask?.cancel()
  }

  @discardableResult
  public func refreshTokenIfNeeded() async throws -> String {
    enum RefreshPlan {
      case returnToken(String)
      case awaitTask(Task<String, Error>)
    }

    // Read credentials, capture generation, and coalesce concurrent refreshes atomically.
    let plan: RefreshPlan = try refreshLock.withLock {
      guard let token = secrets.read(key: Self.keyAccessToken), !token.isEmpty else {
        throw Tone3000Error.notAuthenticated
      }
      if let expStr = secrets.read(key: Self.keyExpiresAt),
        let exp = Double(expStr),
        Date().timeIntervalSince1970 < exp - 60
      {
        return .returnToken(token)
      }
      guard let refresh = secrets.read(key: Self.keyRefreshToken), !refresh.isEmpty else {
        return .returnToken(token)
      }
      let clientID = secrets.read(key: Self.keyPublishable) ?? ""
      guard !clientID.isEmpty else { return .returnToken(token) }

      if let existing = inFlightRefresh, existing.generation == authGeneration {
        return .awaitTask(existing.task)
      }

      let startedGen = authGeneration
      nextRefreshID &+= 1
      let taskID = nextRefreshID
      let created = Task<String, Error> { [weak self] in
        guard let self else { throw Tone3000Error.notAuthenticated }
        defer {
          self.refreshLock.withLock {
            if self.inFlightRefresh?.id == taskID {
              self.inFlightRefresh = nil
            }
          }
        }
        var req = URLRequest(url: Self.baseURL.appendingPathComponent("api/v1/oauth/token"))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("MiniPlayer-iOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        req.httpBody = Self.formURLEncoded([
          ("grant_type", "refresh_token"),
          ("client_id", clientID),
          ("refresh_token", refresh),
        ])
        let (data, resp) = try await self.session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
          throw Tone3000Error.httpError(0, "Non-HTTP token refresh response")
        }
        if (200..<300).contains(http.statusCode) {
          let parsed = try Self.parseTokenPayload(data)
          return try self.refreshLock.withLock {
            guard self.authGeneration == startedGen else {
              throw CancellationError()
            }
            self.writeTokenPayloadLocked(parsed, replaceExisting: false)
            return parsed.accessToken
          }
        }
        if http.statusCode == 400 || http.statusCode == 401 {
          let clearedCurrentSession: Bool = self.refreshLock.withLock {
            guard self.authGeneration == startedGen else { return false }
            self.authGeneration &+= 1
            if self.inFlightRefresh?.id == taskID {
              self.inFlightRefresh = nil
            }
            self.deleteAuthTokensLocked()
            return true
          }
          if clearedCurrentSession {
            throw Tone3000Error.notAuthenticated
          }
          throw CancellationError()
        }
        let errBody = String(data: data, encoding: .utf8) ?? ""
        throw Tone3000Error.httpError(http.statusCode, errBody)
      }
      inFlightRefresh = (id: taskID, generation: startedGen, task: created)
      return .awaitTask(created)
    }

    switch plan {
    case .returnToken(let token):
      return token
    case .awaitTask(let task):
      return try await task.value
    }
  }

  // MARK: - REST Queries

  /// Builds the official TONE3000 v1 catalog request URL (unit-testable). Uses
  /// `/api/v1/tones/search` with `gears=` / `format=ir` for search & IR filtering, and
  /// `/api/v1/tones/{feed}` for personal/curated feeds.
  public static func buildTonesRequestURL(
    feed: Tone3000Feed,
    query: String = "",
    gear: Tone3000GearFilter = .all,
    page: Int = 1
  ) -> URL {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let useSearchEndpoint =
      !trimmedQuery.isEmpty || (gear == .ir && (feed == .trending || feed == .latest))

    let path: String
    if useSearchEndpoint {
      path = "api/v1/tones/search"
    } else {
      switch feed {
      case .trending: path = "api/v1/tones/trending"
      case .latest: path = "api/v1/tones/latest"
      case .favorited: path = "api/v1/tones/favorited"
      case .downloaded: path = "api/v1/tones/downloaded"
      }
    }

    var comps = URLComponents(
      url: Self.baseURL.appendingPathComponent(path),
      resolvingAgainstBaseURL: false)!
    var items: [URLQueryItem] = [
      URLQueryItem(name: "page", value: String(max(1, page))),
      URLQueryItem(name: "page_size", value: "24"),
    ]
    if useSearchEndpoint {
      if !trimmedQuery.isEmpty {
        items.append(URLQueryItem(name: "query", value: trimmedQuery))
        items.append(URLQueryItem(name: "sort", value: "best-match"))
      } else {
        items.append(URLQueryItem(name: "sort", value: feed == .latest ? "newest" : "trending"))
      }
      if gear == .ir {
        items.append(URLQueryItem(name: "format", value: "ir"))
      } else if gear != .all {
        items.append(URLQueryItem(name: "gears", value: gear.rawValue))
      }
    } else {
      if gear == .ir {
        items.append(URLQueryItem(name: "format", value: "ir"))
      } else if gear != .all {
        items.append(URLQueryItem(name: "gear", value: gear.rawValue))
      }
    }
    comps.queryItems = items
    return comps.url!
  }

  public func fetchTones(
    feed: Tone3000Feed,
    query: String = "",
    gear: Tone3000GearFilter = .all,
    page: Int = 1
  ) async throws -> [Tone3000ToneSummary] {
    let token = try await refreshTokenIfNeeded()
    let url = Self.buildTonesRequestURL(feed: feed, query: query, gear: gear, page: page)

    var req = URLRequest(url: url)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("MiniPlayer-iOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")

    let (data, resp) = try await session.data(for: req)
    try Self.validateHTTP(resp, data: data)
    return try Self.decodeToneList(data)
  }

  public func fetchToneDetail(id: String) async throws -> Tone3000ToneSummary {
    guard Self.isValidToneID(id) else {
      throw Tone3000Error.invalidCallback("Invalid tone ID")
    }
    let token = try await refreshTokenIfNeeded()
    var req = URLRequest(url: Self.baseURL.appendingPathComponent("api/v1/tones/\(id)"))
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("MiniPlayer-iOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")

    let (data, resp) = try await session.data(for: req)
    try Self.validateHTTP(resp, data: data)
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw Tone3000Error.decodingError("Expected JSON object")
    }
    let payload = (obj["tone"] as? [String: Any]) ?? (obj["data"] as? [String: Any]) ?? obj
    guard let parsed = Self.parseToneObject(payload) else {
      throw Tone3000Error.decodingError("Missing tone fields")
    }
    return parsed
  }

  public func fetchModels(toneID: String) async throws -> [Tone3000ModelVariant] {
    guard Self.isValidToneID(toneID) else {
      throw Tone3000Error.invalidCallback("Invalid tone ID")
    }
    let token = try await refreshTokenIfNeeded()
    var comps = URLComponents(
      url: Self.baseURL.appendingPathComponent("api/v1/models"),
      resolvingAgainstBaseURL: false)!
    comps.queryItems = [URLQueryItem(name: "tone_id", value: toneID)]
    var req = URLRequest(url: comps.url!)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("MiniPlayer-iOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")

    let (data, resp) = try await session.data(for: req)
    try Self.validateHTTP(resp, data: data)
    return try Self.decodeModelList(data)
  }

  public func downloadModelData(variant: Tone3000ModelVariant) async throws -> Data {
    guard Self.isAllowedHttpsURL(variant.modelURL) else {
      throw Tone3000Error.invalidCallback("Model download URL must use HTTPS")
    }
    var req = URLRequest(url: variant.modelURL)
    if Self.isTrustedTone3000Host(variant.modelURL),
      let token = try? await refreshTokenIfNeeded()
    {
      req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    req.setValue("MiniPlayer-iOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
    return try await downloadBoundedBytes(for: req, maxBytes: 64 * 1024 * 1024)
  }

  /// Downloads a tone hardware photo thumbnail (HTTPS-only, streamed with strict 8 MB ceiling).
  public func downloadImageData(from url: URL) async throws -> Data {
    guard Self.isAllowedHttpsURL(url) else {
      throw Tone3000Error.invalidCallback("Image URL must use HTTPS")
    }
    var req = URLRequest(url: url)
    req.setValue("MiniPlayer-iOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
    return try await downloadBoundedBytes(for: req, maxBytes: 8 * 1024 * 1024)
  }

  public func downloadBoundedBytes(for request: URLRequest, maxBytes: Int) async throws -> Data {
    guard let initialURL = request.url, Self.isAllowedHttpsURL(initialURL) else {
      throw Tone3000Error.invalidCallback("Download URL must use HTTPS")
    }
    let delegate = BoundedDownloadTaskDelegate(maxBytes: maxBytes)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let dataTask = session.dataTask(with: request)
        delegate.start(task: dataTask, continuation: continuation)
      }
    } onCancel: {
      delegate.cancel()
    }
  }

  public static func isAllowedHttpsURL(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https",
      let host = url.host?.lowercased(), !host.isEmpty
    else { return false }
    return true
  }

  public static func isTrustedTone3000Host(_ url: URL) -> Bool {
    guard isAllowedHttpsURL(url), let host = url.host?.lowercased() else { return false }
    return host == "tone3000.com" || host.hasSuffix(".tone3000.com")
  }

  public static func isValidToneID(_ raw: String) -> Bool {
    guard !raw.isEmpty, raw.count <= 64 else { return false }
    return raw.unicodeScalars.allSatisfy { s in
      (s.value >= 0x30 && s.value <= 0x39)  // 0-9
        || (s.value >= 0x41 && s.value <= 0x5A)  // A-Z
        || (s.value >= 0x61 && s.value <= 0x7A)  // a-z
        || s == "-" || s == "_"
    }
  }

  // MARK: - Decoding helpers (unit-testable)

  public static func decodeToneList(_ data: Data) throws -> [Tone3000ToneSummary] {
    let raw = try JSONSerialization.jsonObject(with: data)
    let array: [[String: Any]]
    if let direct = raw as? [[String: Any]] {
      array = direct
    } else if let dict = raw as? [String: Any] {
      if let list = dict["data"] as? [[String: Any]] {
        array = list
      } else if let list = dict["tones"] as? [[String: Any]] {
        array = list
      } else if let list = dict["results"] as? [[String: Any]] {
        array = list
      } else {
        array = []
      }
    } else {
      throw Tone3000Error.decodingError("Invalid tone list container")
    }
    return array.compactMap(parseToneObject)
  }

  public static func decodeModelList(_ data: Data) throws -> [Tone3000ModelVariant] {
    let raw = try JSONSerialization.jsonObject(with: data)
    let array: [[String: Any]]
    if let direct = raw as? [[String: Any]] {
      array = direct
    } else if let dict = raw as? [String: Any] {
      array =
        (dict["data"] as? [[String: Any]])
        ?? (dict["models"] as? [[String: Any]])
        ?? (dict["results"] as? [[String: Any]])
        ?? []
    } else {
      throw Tone3000Error.decodingError("Invalid model list container")
    }
    return array.compactMap { obj -> Tone3000ModelVariant? in
      guard let urlStr = (obj["model_url"] as? String) ?? (obj["url"] as? String),
        let url = URL(string: urlStr),
        Self.isAllowedHttpsURL(url)
      else { return nil }
      let id = stringValue(obj["id"]) ?? url.lastPathComponent
      let name = (obj["name"] as? String)?.nonBlank ?? url.deletingPathExtension().lastPathComponent
      let sizeRaw = (obj["size"] as? String)?.nonBlank ?? "Standard"
      let size = sizeRaw.prefix(1).uppercased() + sizeRaw.dropFirst()
      let archRaw =
        stringValue(obj["architecture_version"]) ?? stringValue(obj["architecture"]) ?? ""
      let ext = url.pathExtension.lowercased().isEmpty ? "nam" : url.pathExtension.lowercased()
      let arch: String = {
        if ext == "wav" { return "IR WAV" }
        if archRaw == "2" || archRaw.lowercased().contains("a2") { return "NAM A2" }
        if archRaw == "1" { return "NAM A1" }
        return archRaw.isEmpty ? "NAM" : archRaw
      }()
      return Tone3000ModelVariant(
        id: id, name: name, sizeLabel: size, architecture: arch, modelURL: url, fileExtension: ext)
    }
  }

  private static func parseToneObject(_ obj: [String: Any]) -> Tone3000ToneSummary? {
    guard let id = stringValue(obj["id"]) else { return nil }
    let title =
      (obj["title"] as? String)?.nonBlank ?? (obj["name"] as? String)?.nonBlank ?? "Tone #\(id)"
    let userObj = obj["user"] as? [String: Any]
    let creator =
      (userObj?["username"] as? String)?.nonBlank
      ?? (obj["username"] as? String)?.nonBlank
      ?? (obj["creator"] as? String)?.nonBlank
      ?? "TONE3000"
    let gear = (obj["gear"] as? String)?.nonBlank ?? (obj["platform"] as? String)?.nonBlank ?? "amp"
    let formatStr = (obj["format"] as? String)?.lowercased() ?? ""
    let desc = (obj["description"] as? String) ?? ""
    let dl = (obj["downloads_count"] as? Int) ?? (obj["downloads"] as? Int) ?? 0
    let fav = (obj["favorites_count"] as? Int) ?? (obj["favorites"] as? Int) ?? 0
    let lowerGear = gear.lowercased()
    let isIR =
      formatStr == "ir" || lowerGear.contains("ir") || lowerGear == "cab" || lowerGear == "space"
    let isPedal = lowerGear.contains("pedal") || lowerGear.contains("outboard")
    let isFullRig = lowerGear.contains("full") || lowerGear == "amp-cab" || lowerGear == "amp_cab"
    let modelsCount = (obj["models_count"] as? Int) ?? ((obj["models"] as? [Any])?.count ?? 1)
    let rawImages = (obj["images"] as? [String]) ?? []
    let validImages = rawImages.filter { str in
      guard let u = URL(string: str) else { return false }
      return Self.isAllowedHttpsURL(u)
    }
    let avatarURL = (userObj?["avatar_url"] as? String)
      .flatMap { URL(string: $0) }
      .flatMap { Self.isAllowedHttpsURL($0) ? $0 : nil }
    return Tone3000ToneSummary(
      id: id, title: title, creator: creator, gear: gear, description: desc,
      downloadsCount: dl, favoritesCount: fav, isIR: isIR, isFullRig: isFullRig,
      isPedal: isPedal, modelsCount: modelsCount, images: validImages, creatorAvatarURL: avatarURL)
  }

  private static func stringValue(_ raw: Any?) -> String? {
    if let s = raw as? String, !s.isEmpty { return s }
    if let n = raw as? NSNumber { return n.stringValue }
    return nil
  }

  private static func validateHTTP(_ resp: URLResponse, data: Data) throws {
    guard let http = resp as? HTTPURLResponse else {
      throw Tone3000Error.httpError(0, "Non-HTTP response")
    }
    guard (200..<300).contains(http.statusCode) else {
      let body = String(data: data, encoding: .utf8) ?? ""
      throw Tone3000Error.httpError(http.statusCode, body)
    }
  }

  private static func parseTokenPayload(_ data: Data) throws -> ParsedTokenPayload {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let access = obj["access_token"] as? String, !access.isEmpty
    else {
      throw Tone3000Error.decodingError("Token payload missing access_token")
    }
    let refresh = (obj["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let expiresAt: Double? = {
      guard
        let expiresIn = (obj["expires_in"] as? Double)
          ?? (obj["expires_in"] as? Int).map(Double.init),
        expiresIn.isFinite, expiresIn > 0
      else { return nil }
      return Date().timeIntervalSince1970 + expiresIn
    }()
    return ParsedTokenPayload(accessToken: access, refreshToken: refresh, expiresAt: expiresAt)
  }

  private func writeTokenPayloadLocked(_ payload: ParsedTokenPayload, replaceExisting: Bool) {
    _ = secrets.write(key: Self.keyAccessToken, value: payload.accessToken)
    if let refresh = payload.refreshToken {
      _ = secrets.write(key: Self.keyRefreshToken, value: refresh)
    } else if replaceExisting {
      secrets.delete(key: Self.keyRefreshToken)
    }
    if let exp = payload.expiresAt {
      _ = secrets.write(key: Self.keyExpiresAt, value: String(exp))
    } else if replaceExisting {
      secrets.delete(key: Self.keyExpiresAt)
    }
  }
}

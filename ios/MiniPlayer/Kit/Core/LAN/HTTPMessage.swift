// Minimal, dependency-free HTTP/1.1 primitives for the LAN Web Studio:
// an incremental request parser, a response model that can stream files,
// RFC 7233 single byte-range parsing, multipart/form-data parsing and JSON
// helpers. Everything here is socket-free and unit-testable.

import Foundation

// MARK: - Request

/// Parsed request line + headers (body not yet received).
public struct HTTPRequestHead: Sendable, Equatable {
  /// Upper-case method token, e.g. `GET`.
  public var method: String
  /// Raw request target as sent (`/api/tracks?q=a%20b`).
  public var target: String
  /// Percent-decoded path without the query (`/api/tracks`).
  public var path: String
  /// Percent-decoded query parameters (`+` decodes to space; last one wins).
  public var query: [String: String]
  /// `HTTP/1.1` or `HTTP/1.0`.
  public var version: String
  /// Header fields with lower-cased names; repeated fields are joined by ", ".
  public var headers: [String: String]
  /// Declared `Content-Length` (0 when absent).
  public var contentLength: Int64

  public init(
    method: String, target: String, path: String, query: [String: String] = [:],
    version: String = "HTTP/1.1", headers: [String: String] = [:], contentLength: Int64 = 0
  ) {
    self.method = method
    self.target = target
    self.path = path
    self.query = query
    self.version = version
    self.headers = headers
    self.contentLength = contentLength
  }

  /// Case-insensitive header lookup.
  public func header(_ name: String) -> String? { headers[name.lowercased()] }

  /// Media type of the body without parameters, lower-cased (e.g. `application/json`).
  public var mediaType: String? {
    guard let ct = header("content-type") else { return nil }
    return ct.split(separator: ";").first.map {
      $0.trimmingCharacters(in: .whitespaces).lowercased()
    }
  }
}

/// A complete HTTP request.
public struct HTTPRequest: Sendable, Equatable {
  public var method: String
  public var target: String
  public var path: String
  public var query: [String: String]
  public var version: String
  public var headers: [String: String]
  public var body: Data

  public init(head: HTTPRequestHead, body: Data = Data()) {
    method = head.method
    target = head.target
    path = head.path
    query = head.query
    version = head.version
    headers = head.headers
    self.body = body
  }

  /// Convenience initializer (tests / in-process callers). `target` may carry a
  /// query string; header names are lower-cased. Unparseable targets map to
  /// path `/` (the router then reports 404 for anything unexpected).
  public init(
    method: String, target: String, headers: [String: String] = [:], body: Data = Data()
  ) {
    let parsed = HTTPRequest.parseTarget(target) ?? (path: target, query: [:])
    var h: [String: String] = [:]
    for (k, v) in headers { h[k.lowercased()] = v }
    if h["content-length"] == nil && !body.isEmpty { h["content-length"] = String(body.count) }
    self.method = method.uppercased()
    self.target = target
    self.path = parsed.path
    self.query = parsed.query
    self.version = "HTTP/1.1"
    self.headers = h
    self.body = body
  }

  public var head: HTTPRequestHead {
    HTTPRequestHead(
      method: method, target: target, path: path, query: query, version: version,
      headers: headers, contentLength: Int64(headers["content-length"] ?? "") ?? Int64(body.count))
  }

  public func header(_ name: String) -> String? { headers[name.lowercased()] }

  public var mediaType: String? { head.mediaType }

  /// Decodes the body as JSON (ISO-8601 or seconds-since-1970 dates).
  public func decodeJSON<T: Decodable>(_ type: T.Type) throws -> T {
    try HTTPJSON.decoder().decode(type, from: body)
  }

  /// Splits a request target into percent-decoded path and query map.
  /// Returns nil for undecodable percent escapes or NUL bytes.
  public static func parseTarget(_ target: String) -> (path: String, query: [String: String])? {
    var rawPath = target
    var rawQuery = ""
    if let q = target.firstIndex(of: "?") {
      rawPath = String(target[..<q])
      rawQuery = String(target[target.index(after: q)...])
    }
    if let hash = rawQuery.firstIndex(of: "#") { rawQuery = String(rawQuery[..<hash]) }
    guard let path = rawPath.removingPercentEncoding, !path.contains("\u{0}") else { return nil }
    var query: [String: String] = [:]
    for pair in rawQuery.split(separator: "&", omittingEmptySubsequences: true) {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let rawKey = String(parts[0]).replacingOccurrences(of: "+", with: " ")
      let rawValue =
        parts.count > 1 ? String(parts[1]).replacingOccurrences(of: "+", with: " ") : ""
      guard let key = rawKey.removingPercentEncoding,
        let value = rawValue.removingPercentEncoding,
        !key.contains("\u{0}"), !value.contains("\u{0}")
      else { return nil }
      if !key.isEmpty { query[key] = value }
    }
    return (path, query)
  }
}

// MARK: - Incremental parser

/// Result of feeding bytes into `HTTPRequestParser`.
public enum HTTPParseEvent: Sendable, Equatable {
  /// More bytes are needed.
  case needMore
  /// Request line and headers were parsed (reported exactly once). The caller
  /// may now either keep feeding (call `feed(Data())` to re-check buffered
  /// bytes) or take over the body with `takeBufferedBody()` for streaming.
  case headersComplete(HTTPRequestHead)
  /// The full request including its `Content-Length` body is available.
  case complete(HTTPRequest)
  /// Malformed or over-limit request; respond with this status and close.
  case failure(Int)
}

/// Incremental HTTP/1.1 request parser (single request per connection).
public final class HTTPRequestParser {
  /// Maximum size of request line + headers (431 when exceeded).
  public static let maxHeaderBytes = 32 * 1024
  /// Absolute ceiling for a declared body (413 when exceeded).
  public static let maxBodyBytes: Int64 = 2 * 1024 * 1024 * 1024
  /// Default ceiling for bodies buffered in memory (streamed uploads bypass it).
  public static let defaultMaxBufferedBodyBytes: Int64 = 32 * 1024 * 1024
  /// Security and framing headers that must never appear more than once (400 on duplicate).
  private static let singletonHeaders: Set<String> = [
    "host", "content-length", "transfer-encoding",
    "origin", "referer", "sec-fetch-site", "x-studio-pin",
  ]

  /// Ceiling for bodies buffered in memory by `feed` (streamed uploads bypass it).
  public var maxBufferedBodyBytes: Int64

  private var buffer = Data()
  private var head: HTTPRequestHead?
  private var reportedHead = false
  private var failed: Int?
  private var detached = false

  public init(maxBufferedBodyBytes: Int64 = HTTPRequestParser.defaultMaxBufferedBodyBytes) {
    self.maxBufferedBodyBytes = maxBufferedBodyBytes
  }

  /// The parsed head once available.
  public var requestHead: HTTPRequestHead? { head }

  /// Appends bytes and advances the state machine.
  public func feed(_ data: Data) -> HTTPParseEvent {
    if let failed { return .failure(failed) }
    if detached { return .needMore }

    if let head, reportedHead {
      if head.contentLength > maxBufferedBodyBytes { return fail(413) }
      let need = Int(head.contentLength)
      if !data.isEmpty, buffer.count < need {
        let remaining = need - buffer.count
        if data.count <= remaining {
          buffer.append(data)
        } else {
          buffer.append(data.prefix(remaining))
        }
      }
      guard buffer.count >= need else { return .needMore }
      let body = buffer.subdata(in: 0..<need)
      buffer = buffer.subdata(in: need..<buffer.count)
      return .complete(HTTPRequest(head: head, body: body))
    }

    if !data.isEmpty { buffer.append(data) }

    if head == nil {
      guard let end = buffer.range(of: Data([13, 10, 13, 10])) else {
        if buffer.count > Self.maxHeaderBytes { return fail(431) }
        return .needMore
      }
      if end.lowerBound > Self.maxHeaderBytes { return fail(431) }
      let headBytes = buffer.subdata(in: 0..<end.lowerBound)
      buffer = buffer.subdata(in: end.upperBound..<buffer.count)
      switch Self.parseHead(headBytes) {
      case .success(let h): head = h
      case .failure(let status): return fail(status.code)
      }
    }
    guard let head else { return .needMore }
    if !reportedHead {
      reportedHead = true
      return .headersComplete(head)
    }
    return .needMore
  }

  /// Returns (and forgets) all body bytes buffered after the head. Afterwards
  /// the parser ignores further input; the caller owns the body stream.
  public func takeBufferedBody() -> Data {
    detached = true
    let d = buffer
    buffer = Data()
    return d
  }

  /// Releases any buffered body bytes and detaches the parser (e.g. after preflight rejection).
  public func discardBufferedBody() {
    detached = true
    buffer = Data()
  }

  /// Resets for another request (any leftover pipelined bytes are kept).
  public func reset() {
    head = nil
    reportedHead = false
    failed = nil
    detached = false
  }

  private func fail(_ status: Int) -> HTTPParseEvent {
    failed = status
    buffer = Data()
    return .failure(status)
  }

  struct ParseStatus: Error { let code: Int }

  static func parseHead(_ bytes: Data) -> Result<HTTPRequestHead, ParseStatus> {
    if bytes.contains(0) { return .failure(ParseStatus(code: 400)) }
    // Header bytes are ISO-8859-1 per RFC 7230 (lossless for any byte).
    guard let text = String(data: bytes, encoding: .isoLatin1) else {
      return .failure(ParseStatus(code: 400))
    }
    var lines = text.components(separatedBy: "\r\n")
    // Tolerate leading empty lines (RFC 7230 §3.5).
    while let first = lines.first, first.isEmpty { lines.removeFirst() }
    guard let requestLine = lines.first else { return .failure(ParseStatus(code: 400)) }
    let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return .failure(ParseStatus(code: 400)) }
    let method = String(parts[0])
    let target = String(parts[1])
    let version = String(parts[2])
    guard !method.isEmpty, method.count <= 16,
      method.unicodeScalars.allSatisfy({ ($0.value >= 65 && $0.value <= 90) || $0 == "-" })
    else { return .failure(ParseStatus(code: 400)) }
    guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
      return .failure(ParseStatus(code: version.hasPrefix("HTTP/") ? 505 : 400))
    }
    guard target.hasPrefix("/"),
      !target.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }),
      let parsedTarget = HTTPRequest.parseTarget(target)
    else { return .failure(ParseStatus(code: 400)) }
    let path = parsedTarget.path
    let query = parsedTarget.query

    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      if line.isEmpty { continue }
      if line.first == " " || line.first == "\t" { return .failure(ParseStatus(code: 400)) }
      guard let colon = line.firstIndex(of: ":") else { return .failure(ParseStatus(code: 400)) }
      let name = line[..<colon].lowercased()
      guard !name.isEmpty, name.unicodeScalars.allSatisfy({ isTokenChar($0) }) else {
        return .failure(ParseStatus(code: 400))
      }
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      if let existing = headers[name] {
        if Self.singletonHeaders.contains(name) { return .failure(ParseStatus(code: 400)) }
        headers[name] = existing + ", " + value
      } else {
        headers[name] = value
      }
    }
    if version == "HTTP/1.1" && headers["host"] == nil {
      // Be lenient: many tiny clients omit Host; we serve a single origin.
    }
    if headers["transfer-encoding"] != nil && headers["content-length"] != nil {
      return .failure(ParseStatus(code: 400))
    }
    if let te = headers["transfer-encoding"], te.lowercased() != "identity" {
      return .failure(ParseStatus(code: 501))
    }
    var length: Int64 = 0
    if let cl = headers["content-length"] {
      guard !cl.isEmpty, cl.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), cl.count <= 19,
        let n = Int64(cl)
      else { return .failure(ParseStatus(code: 400)) }
      if n > maxBodyBytes { return .failure(ParseStatus(code: 413)) }
      length = n
    }
    return .success(
      HTTPRequestHead(
        method: method, target: target, path: path, query: query, version: version,
        headers: headers, contentLength: length))
  }

  private static func isTokenChar(_ s: Unicode.Scalar) -> Bool {
    switch s {
    case "a"..."z", "A"..."Z", "0"..."9": return true
    case "!", "#", "$", "%", "&", "'", "*", "+", "-", ".", "^", "_", "`", "|", "~": return true
    default: return false
    }
  }
}

// MARK: - Response

public struct HTTPResponse: Sendable {
  public enum Body: Sendable, Equatable {
    case data(Data)
    /// A file (or a validated byte range of it), streamed in chunks.
    case file(URL, range: ClosedRange<Int64>?)
  }

  public var status: Int
  /// Header fields (canonical capitalization); `Content-Length` and
  /// `Connection` are filled in by `serializeHead()` when absent.
  public var headers: [String: String]
  public var body: Body
  /// True for HEAD responses: headers (incl. Content-Length) but no body bytes.
  public var omitBody: Bool

  public init(
    status: Int = 200, headers: [String: String] = [:], body: Body = .data(Data()),
    omitBody: Bool = false
  ) {
    self.status = status
    self.headers = headers
    self.body = body
    self.omitBody = omitBody
  }

  /// Case-insensitive header lookup.
  public func header(_ name: String) -> String? {
    let lower = name.lowercased()
    return headers.first { $0.key.lowercased() == lower }?.value
  }

  /// Number of body bytes the response represents.
  public var contentLength: Int64 {
    switch body {
    case .data(let d): return Int64(d.count)
    case .file(let url, let range):
      if let range { return range.upperBound - range.lowerBound + 1 }
      return HTTPResponse.fileSize(url) ?? 0
    }
  }

  /// Status line + headers + blank line.
  public func serializeHead() -> Data {
    var out = "HTTP/1.1 \(status) \(HTTPResponse.reasonPhrase(status))\r\n"
    var fields = headers
    func hasHeader(_ lower: String) -> Bool {
      fields.keys.contains { $0.lowercased() == lower }
    }
    if !hasHeader("content-length") && status >= 200 && status != 204 && status != 304 {
      fields["Content-Length"] = String(contentLength)
    }
    if !hasHeader("connection") {
      fields["Connection"] = "close"
    }
    if !hasHeader("x-content-type-options") {
      fields["X-Content-Type-Options"] = "nosniff"
    }
    if !hasHeader("referrer-policy") {
      fields["Referrer-Policy"] = "no-referrer"
    }
    let mediaType = fields.first { $0.key.lowercased() == "content-type" }?.value
      .split(separator: ";").first?
      .trimmingCharacters(in: .whitespaces).lowercased()
    if mediaType == "text/html" {
      if !hasHeader("x-frame-options") {
        fields["X-Frame-Options"] = "DENY"
      }
      if !hasHeader("content-security-policy") {
        fields["Content-Security-Policy"] = "frame-ancestors 'none'"
      }
    }
    for key in fields.keys.sorted() {
      out += "\(Self.sanitize(key)): \(Self.sanitize(fields[key] ?? ""))\r\n"
    }
    out += "\r\n"
    return Data(out.utf8)
  }

  /// Body bytes (reads the file range for `.file` bodies; for tests / small files).
  public func bodyData() -> Data {
    switch body {
    case .data(let d): return d
    case .file(let url, let range):
      guard let fh = try? FileHandle(forReadingFrom: url) else { return Data() }
      defer { try? fh.close() }
      let start = range?.lowerBound ?? 0
      let count = Int(contentLength)
      do {
        try fh.seek(toOffset: UInt64(start))
        return try fh.read(upToCount: count) ?? Data()
      } catch {
        return Data()
      }
    }
  }

  private static func sanitize(_ s: String) -> String {
    String(
      s.unicodeScalars.filter { $0 != "\r" && $0 != "\n" && $0 != "\u{0}" }.map(Character.init))
  }

  public static func fileSize(_ url: URL) -> Int64? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      (attrs[.type] as? FileAttributeType) != .typeDirectory,
      let n = attrs[.size] as? NSNumber
    else { return nil }
    return n.int64Value
  }

  public static func reasonPhrase(_ status: Int) -> String {
    switch status {
    case 100: return "Continue"
    case 200: return "OK"
    case 201: return "Created"
    case 204: return "No Content"
    case 206: return "Partial Content"
    case 304: return "Not Modified"
    case 400: return "Bad Request"
    case 401: return "Unauthorized"
    case 403: return "Forbidden"
    case 404: return "Not Found"
    case 405: return "Method Not Allowed"
    case 408: return "Request Timeout"
    case 409: return "Conflict"
    case 411: return "Length Required"
    case 413: return "Payload Too Large"
    case 415: return "Unsupported Media Type"
    case 416: return "Range Not Satisfiable"
    case 429: return "Too Many Requests"
    case 431: return "Request Header Fields Too Large"
    case 500: return "Internal Server Error"
    case 501: return "Not Implemented"
    case 503: return "Service Unavailable"
    case 505: return "HTTP Version Not Supported"
    default: return "Status \(status)"
    }
  }

  // MARK: Builders

  /// JSON response (ISO-8601 dates, sorted keys).
  public static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
    do {
      let data = try HTTPJSON.encoder().encode(value)
      return HTTPResponse(
        status: status,
        headers: ["Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store"],
        body: .data(data))
    } catch {
      return .error(500, "Encoding failed: \(error.localizedDescription)")
    }
  }

  /// `{"error": message, "status": status}` JSON error.
  public static func error(_ status: Int, _ message: String) -> HTTPResponse {
    json(HTTPErrorBody(error: message, status: status), status: status)
  }

  public static func html(_ html: String, status: Int = 200) -> HTTPResponse {
    HTTPResponse(
      status: status,
      headers: [
        "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
        "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
        "X-Frame-Options": "DENY", "Content-Security-Policy": "frame-ancestors 'none'",
      ],
      body: .data(Data(html.utf8)))
  }

  public static func text(_ text: String, status: Int = 200) -> HTTPResponse {
    HTTPResponse(
      status: status, headers: ["Content-Type": "text/plain; charset=utf-8"],
      body: .data(Data(text.utf8)))
  }

  /// File response honoring an optional `Range` header: 200 (full), 206
  /// (partial + `Content-Range`) or 416 (`Content-Range: bytes */size`).
  /// Returns 404 when the file does not exist.
  public static func file(_ url: URL, rangeHeader: String?, contentType: String? = nil)
    -> HTTPResponse
  {
    guard let size = fileSize(url) else { return .error(404, "File not found") }
    var headers: [String: String] = [
      "Accept-Ranges": "bytes",
      "Content-Type": contentType ?? MimeType.forExtension(url.pathExtension),
      "Cache-Control": "private, max-age=0",
    ]
    switch ByteRange.parse(rangeHeader, size: size) {
    case .full:
      return HTTPResponse(status: 200, headers: headers, body: .file(url, range: nil))
    case .partial(let r):
      headers["Content-Range"] = "bytes \(r.lowerBound)-\(r.upperBound)/\(size)"
      return HTTPResponse(status: 206, headers: headers, body: .file(url, range: r))
    case .unsatisfiable:
      headers["Content-Range"] = "bytes */\(size)"
      headers["Content-Type"] = "text/plain; charset=utf-8"
      return HTTPResponse(status: 416, headers: headers, body: .data(Data()))
    }
  }
}

/// Body of `HTTPResponse.error`.
public struct HTTPErrorBody: Codable, Sendable, Equatable {
  public var error: String
  public var status: Int
}

/// Shared JSON coders (fresh instances; coders are not shared across threads).
public enum HTTPJSON {
  public static func encoder() -> JSONEncoder {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.sortedKeys]
    return e
  }

  public static func decoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .custom { decoder in
      let c = try decoder.singleValueContainer()
      if let secs = try? c.decode(Double.self) { return Date(timeIntervalSince1970: secs) }
      let s = try c.decode(String.self)
      let f = ISO8601DateFormatter()
      if let date = f.date(from: s) { return date }
      f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let date = f.date(from: s) { return date }
      throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date \(s)")
    }
    return d
  }
}

// MARK: - Byte ranges

public enum ByteRangeResult: Sendable, Equatable {
  /// No (or an ignorable/malformed) Range header: send the whole entity.
  case full
  /// A satisfiable range, clamped to the entity size.
  case partial(ClosedRange<Int64>)
  /// 416 Range Not Satisfiable.
  case unsatisfiable
}

public enum ByteRange {
  /// Parses `bytes=a-b`, `bytes=a-` or `bytes=-n` against an entity of `size`
  /// bytes. Only the first range of a multi-range request is honored.
  /// Syntactically invalid headers are ignored (RFC 7233 §3.1) → `.full`.
  public static func parse(_ header: String?, size: Int64) -> ByteRangeResult {
    guard let header = header?.trimmingCharacters(in: .whitespaces), !header.isEmpty else {
      return .full
    }
    guard header.lowercased().hasPrefix("bytes=") else { return .full }
    let spec =
      header.dropFirst(6).split(separator: ",").first.map {
        $0.trimmingCharacters(in: .whitespaces)
      } ?? ""
    guard let dash = spec.firstIndex(of: "-") else { return .full }
    let first = spec[..<dash].trimmingCharacters(in: .whitespaces)
    let last = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
    func number(_ s: String) -> Int64? {
      guard !s.isEmpty, s.count <= 19, s.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else {
        return nil
      }
      return Int64(s)
    }
    if first.isEmpty {
      // Suffix range: last n bytes.
      guard let n = number(last) else { return .full }
      guard n > 0, size > 0 else { return .unsatisfiable }
      return .partial(max(0, size - n)...(size - 1))
    }
    guard let a = number(first) else { return .full }
    var b: Int64 = size - 1
    if !last.isEmpty {
      guard let parsed = number(last) else { return .full }
      guard parsed >= a else { return .full }
      b = min(parsed, size - 1)
    }
    guard a < size else { return .unsatisfiable }
    return .partial(a...b)
  }
}

// MARK: - Multipart

public struct MultipartPart: Sendable, Equatable {
  /// Form field name (`name="..."`).
  public var name: String?
  /// Uploaded file name (`filename="..."`), nil for plain fields.
  public var filename: String?
  public var contentType: String?
  /// Part headers with lower-cased names.
  public var headers: [String: String]
  public var data: Data

  public init(
    name: String?, filename: String?, contentType: String?, headers: [String: String], data: Data
  ) {
    self.name = name
    self.filename = filename
    self.contentType = contentType
    self.headers = headers
    self.data = data
  }
}

public enum MultipartParser {
  /// Extracts the boundary parameter from a `multipart/form-data` Content-Type.
  public static func boundary(fromContentType contentType: String?) -> String? {
    guard let ct = contentType, ct.lowercased().contains("multipart/") else { return nil }
    for param in splitParams(ct).dropFirst() {
      if param.key == "boundary", !param.value.isEmpty, param.value.count <= 200 {
        return param.value
      }
    }
    return nil
  }

  /// Parses a complete multipart body. Returns nil when the structure is invalid.
  public static func parse(_ body: Data, boundary: String) -> [MultipartPart]? {
    let data = body.startIndex == 0 ? body : Data(body)
    let delimiter = Data(("--" + boundary).utf8)
    let crlf = Data([13, 10])
    let headerEnd = Data([13, 10, 13, 10])
    let nextDelimiter = crlf + delimiter
    guard var cursor = data.range(of: delimiter)?.upperBound else { return nil }
    var parts: [MultipartPart] = []
    while true {
      // After a delimiter: "--" closes the body, otherwise CRLF + part.
      if cursor + 2 <= data.count, data[cursor] == 45, data[cursor + 1] == 45 { return parts }
      // Skip transport padding up to CRLF.
      guard let lineEnd = data.range(of: crlf, in: cursor..<data.count) else { return nil }
      let partStart = lineEnd.upperBound
      guard let hEnd = data.range(of: headerEnd, in: partStart..<data.count) else {
        // A part with no headers starts directly with CRLF.
        return nil
      }
      let headerText =
        String(data: data.subdata(in: partStart..<hEnd.lowerBound), encoding: .utf8)
        ?? String(data: data.subdata(in: partStart..<hEnd.lowerBound), encoding: .isoLatin1)
        ?? ""
      var headers: [String: String] = [:]
      for line in headerText.components(separatedBy: "\r\n") where !line.isEmpty {
        guard let colon = line.firstIndex(of: ":") else { continue }
        headers[line[..<colon].lowercased().trimmingCharacters(in: .whitespaces)] =
          line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      }
      let bodyStart = hEnd.upperBound
      guard let end = data.range(of: nextDelimiter, in: bodyStart..<data.count) else {
        return nil
      }
      var name: String?
      var filename: String?
      if let cd = headers["content-disposition"] {
        for p in splitParams(cd).dropFirst() {
          switch p.key {
          case "name": name = p.value
          case "filename": if filename == nil { filename = p.value }
          case "filename*":
            // RFC 5987: charset'lang'percent-encoded
            let comps = p.value.components(separatedBy: "'")
            if comps.count == 3, let decoded = comps[2].removingPercentEncoding {
              filename = decoded
            }
          default: break
          }
        }
      }
      parts.append(
        MultipartPart(
          name: name, filename: filename, contentType: headers["content-type"],
          headers: headers, data: data.subdata(in: bodyStart..<end.lowerBound)))
      cursor = end.upperBound
    }
  }

  /// Splits `value; k=v; k2="quoted; v"` into [(first, ""), (k, v), ...].
  static func splitParams(_ s: String) -> [(key: String, value: String)] {
    var result: [(key: String, value: String)] = []
    var current = ""
    var inQuotes = false
    var escaped = false
    var segments: [String] = []
    for ch in s {
      if escaped {
        current.append(ch)
        escaped = false
        continue
      }
      if ch == "\\" && inQuotes {
        escaped = true
        continue
      }
      if ch == "\"" {
        inQuotes.toggle()
        current.append(ch)
        continue
      }
      if ch == ";" && !inQuotes {
        segments.append(current)
        current = ""
        continue
      }
      current.append(ch)
    }
    segments.append(current)
    for (i, seg) in segments.enumerated() {
      let t = seg.trimmingCharacters(in: .whitespaces)
      if i == 0 {
        result.append((t.lowercased(), ""))
        continue
      }
      guard let eq = t.firstIndex(of: "=") else {
        result.append((t.lowercased(), ""))
        continue
      }
      let key = t[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
      var value = t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)
      if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
        value = String(value.dropFirst().dropLast())
      }
      result.append((key, value))
    }
    return result
  }
}

// MARK: - MIME types

public enum MimeType {
  public static func forExtension(_ ext: String) -> String {
    switch ext.lowercased() {
    case "mp3": return "audio/mpeg"
    case "m4a", "m4b": return "audio/mp4"
    case "aac": return "audio/aac"
    case "wav": return "audio/wav"
    case "aif", "aiff", "aifc": return "audio/aiff"
    case "caf": return "audio/x-caf"
    case "flac": return "audio/flac"
    case "ogg", "oga": return "audio/ogg"
    case "opus": return "audio/opus"
    case "mp4": return "video/mp4"
    case "m4v": return "video/x-m4v"
    case "mov": return "video/quicktime"
    case "jpg", "jpeg": return "image/jpeg"
    case "png": return "image/png"
    case "gif": return "image/gif"
    case "webp": return "image/webp"
    case "heic": return "image/heic"
    case "json": return "application/json"
    case "html", "htm": return "text/html; charset=utf-8"
    case "txt": return "text/plain; charset=utf-8"
    default: return "application/octet-stream"
    }
  }
}

// LAN Web Studio HTTP server on Network.framework (`NWListener`).
//
// One request per connection (`Connection: close`). Raw `/api/upload` bodies
// are streamed chunk-by-chunk to disk; file responses are sent in 256 KB
// chunks, each sent only after the previous one was consumed (backpressure),
// so neither direction ever holds a whole media file in memory.

import Foundation
import Network

public final class LanStudioServer: @unchecked Sendable {
  public enum State: Sendable, Equatable {
    case stopped
    case starting
    case running(port: UInt16)
    case failed(String)
  }

  /// Size of each chunk read from / written to the socket.
  public static let chunkSize = 256 * 1024
  /// Idle timeout per connection (no bytes received / sent).
  public static let idleTimeout: TimeInterval = 60

  public let handler: LanAPIHandler
  /// Port requested at init (0 = ephemeral, see `port` for the bound one).
  public let requestedPort: UInt16

  private let queue = DispatchQueue(label: "miniplayer.lan.server")
  private let lock = NSLock()
  private var listener: NWListener?
  private var connections: [ObjectIdentifier: LanConnection] = [:]
  private var _state: State = .stopped
  private var _onStateChange: (@Sendable (State) -> Void)?
  private var _onRequestLogged: (@Sendable (String) -> Void)?

  /// - Parameters:
  ///   - port: TCP port; nil uses `handler.store.settings.lanPort` (8088 by
  ///     default); 0 binds an ephemeral port.
  public init(handler: LanAPIHandler, port: UInt16? = nil) {
    self.handler = handler
    self.requestedPort = port ?? handler.store.settings.lanPort
  }

  /// Called (on the server queue) whenever `state` changes.
  public var onStateChange: (@Sendable (State) -> Void)? {
    get { withLock { _onStateChange } }
    set { withLock { _onStateChange = newValue } }
  }

  /// Called after every response with `"METHOD /path STATUS"`.
  public var onRequestLogged: (@Sendable (String) -> Void)? {
    get { withLock { _onRequestLogged } }
    set { withLock { _onRequestLogged = newValue } }
  }

  public var state: State { withLock { _state } }

  public var isRunning: Bool {
    if case .running = state { return true }
    return false
  }

  /// The bound port while running.
  public var port: UInt16? {
    if case .running(let p) = state { return p }
    return nil
  }

  /// `http://<LAN IPv4>:<port>/` while running.
  public var studioURL: URL? {
    guard let port else { return nil }
    return LanAddress.studioURL(port: port)
  }

  /// Number of open client connections.
  public var connectionCount: Int { withLock { connections.count } }

  /// Observable summary of the `NWParameters` used by `start()`.
  public struct ListenerPolicy: Sendable, Equatable {
    public var prohibitsCellular: Bool
    public var allowLocalEndpointReuse: Bool
    public var includePeerToPeer: Bool

    public init(
      prohibitsCellular: Bool, allowLocalEndpointReuse: Bool, includePeerToPeer: Bool
    ) {
      self.prohibitsCellular = prohibitsCellular
      self.allowLocalEndpointReuse = allowLocalEndpointReuse
      self.includePeerToPeer = includePeerToPeer
    }
  }

  /// TCP listener parameters for LAN Web Studio: binds local interfaces while prohibiting cellular
  /// interfaces and peer-to-peer AWDL.
  static func listenerParameters() -> NWParameters {
    let params = NWParameters.tcp
    params.allowLocalEndpointReuse = true
    params.includePeerToPeer = false
    params.prohibitedInterfaceTypes = [.cellular]
    return params
  }

  /// Evaluates the active `NWParameters` configuration used by `start()`.
  public static func effectiveListenerPolicy() -> ListenerPolicy {
    let params = listenerParameters()
    return ListenerPolicy(
      prohibitsCellular: params.prohibitedInterfaceTypes == [.cellular],
      allowLocalEndpointReuse: params.allowLocalEndpointReuse,
      includePeerToPeer: params.includePeerToPeer)
  }

  /// Starts listening. Binding errors (e.g. port in use) are reported
  /// asynchronously through `onStateChange` as `.failed`.
  public func start() throws {
    let alreadyStarted = withLock { listener != nil }
    if alreadyStarted { return }
    let params = Self.listenerParameters()
    let l: NWListener
    do {
      if requestedPort == 0 {
        l = try NWListener(using: params)
      } else {
        guard let p = NWEndpoint.Port(rawValue: requestedPort) else {
          throw LanAPIError(500, "Invalid port \(requestedPort)")
        }
        l = try NWListener(using: params, on: p)
      }
    } catch {
      setState(.failed(error.localizedDescription))
      throw error
    }
    l.stateUpdateHandler = { [weak self] st in self?.listenerStateChanged(st) }
    l.newConnectionHandler = { [weak self] c in self?.accept(c) }
    withLock { listener = l }
    setState(.starting)
    l.start(queue: queue)
  }

  /// Stops listening and closes all connections.
  public func stop() {
    let (l, conns): (NWListener?, [LanConnection]) = withLock {
      let result = (listener, Array(connections.values))
      listener = nil
      connections.removeAll()
      return result
    }
    l?.stateUpdateHandler = nil
    l?.newConnectionHandler = nil
    l?.cancel()
    for c in conns { c.cancel() }
    setState(.stopped)
  }

  // MARK: Private

  private func listenerStateChanged(_ st: NWListener.State) {
    switch st {
    case .ready:
      let bound = withLock { listener?.port?.rawValue } ?? requestedPort
      setState(.running(port: bound))
    case .failed(let error):
      let l = withLock { () -> NWListener? in
        let l = listener
        listener = nil
        return l
      }
      l?.cancel()
      setState(.failed(error.localizedDescription))
    case .waiting(let error):
      setState(.failed(error.localizedDescription))
    case .cancelled:
      break
    default:
      break
    }
  }

  private func accept(_ nw: NWConnection) {
    guard LanAddress.isAllowedPeerEndpoint(nw.endpoint) else {
      nw.cancel()
      return
    }
    let peerIP = LanAddress.canonicalPeerIP(nw.endpoint) ?? "unknown"
    let conn = LanConnection(
      connection: nw, peerIP: peerIP, handler: handler, queue: queue,
      log: { [weak self] line in self?.onRequestLogged?(line) },
      onClose: { [weak self] c in self?.removeConnection(c) })
    let accepted = withLock { () -> Bool in
      guard listener != nil, connections.count < 64 else { return false }
      connections[ObjectIdentifier(conn)] = conn
      return true
    }
    if accepted { conn.start() } else { nw.cancel() }
  }

  private func removeConnection(_ c: LanConnection) {
    withLock { _ = connections.removeValue(forKey: ObjectIdentifier(c)) }
  }

  private func setState(_ s: State) {
    let handler: (@Sendable (State) -> Void)? = withLock {
      guard _state != s else { return nil }
      _state = s
      return _onStateChange
    }
    handler?(s)
  }

  private func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}

// MARK: - Connection

/// One client connection. All mutable state is confined to `queue` (every
/// NWConnection callback and every hop back from async work runs there).
final class LanConnection: @unchecked Sendable {
  private let connection: NWConnection
  private let peerIP: String
  private let handler: LanAPIHandler
  private let queue: DispatchQueue
  private let log: @Sendable (String) -> Void
  private let onClose: @Sendable (LanConnection) -> Void
  private let parser = HTTPRequestParser()

  private var upload: (url: URL, handle: FileHandle, remaining: Int64)?
  private var currentHead: HTTPRequestHead?
  private var responding = false
  private var finalSent = false
  private var peerClosed = false
  private var drained: Int64 = 0
  private var closed = false
  private var idleTimer: DispatchWorkItem?
  private var outFile: FileHandle?

  init(
    connection: NWConnection, peerIP: String, handler: LanAPIHandler, queue: DispatchQueue,
    log: @escaping @Sendable (String) -> Void,
    onClose: @escaping @Sendable (LanConnection) -> Void
  ) {
    self.connection = connection
    self.peerIP = peerIP
    self.handler = handler
    self.queue = queue
    self.log = log
    self.onClose = onClose
  }

  func start() {
    connection.stateUpdateHandler = { [weak self] st in
      switch st {
      case .failed, .cancelled: self?.close()
      default: break
      }
    }
    connection.start(queue: queue)
    touch()
    receive()
  }

  /// Thread-safe external cancellation.
  func cancel() {
    queue.async { self.close() }
  }

  // MARK: Receive

  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: LanStudioServer.chunkSize) {
      [weak self] data, _, isComplete, error in
      guard let self, !self.closed else { return }
      self.touch()
      var wantMore = true
      if let data, !data.isEmpty { wantMore = self.process(data) }
      if error != nil {
        self.close()
        return
      }
      if isComplete {
        // Peer finished sending. If a response is still being produced, let
        // it go out first; otherwise (incomplete request / done) tear down.
        if self.responding && !self.finalSent {
          self.peerClosed = true
          return
        }
        self.close()
        return
      }
      if wantMore { self.receive() }
    }
  }

  /// Bytes of an unwanted request body we keep reading (and discarding)
  /// after an early error response, so the client sees the response instead
  /// of a connection reset.
  static let maxDrainBytes: Int64 = 16 * 1024 * 1024

  /// Returns true to keep receiving (more request bytes, or draining).
  private func process(_ data: Data) -> Bool {
    if upload != nil { return writeUpload(data) }
    if responding {
      drained += Int64(data.count)
      return drained < Self.maxDrainBytes
    }
    return handleEvent(parser.feed(data))
  }

  private func handleEvent(_ event: HTTPParseEvent) -> Bool {
    switch event {
    case .needMore:
      return true
    case .failure(let status):
      respond(.error(status, HTTPResponse.reasonPhrase(status)), method: "?", path: "?")
      return true
    case .headersComplete(let head):
      currentHead = head
      if let rejection = handler.preflight(head, peerIP: peerIP) {
        parser.discardBufferedBody()
        respond(rejection, method: head.method, path: head.path)
        return true
      }
      if head.header("expect")?.lowercased() == "100-continue" {
        connection.send(
          content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),
          completion: .contentProcessed { _ in })
      }
      if handler.isStreamingUpload(head) {
        let name = handler.uploadName(head) ?? "upload"
        do {
          let (url, fh) = try handler.beginStreamingUpload(name: name)
          upload = (url, fh, head.contentLength)
        } catch let e as LanAPIError {
          parser.discardBufferedBody()
          respond(.error(e.status, e.message), method: head.method, path: head.path)
          return true
        } catch {
          parser.discardBufferedBody()
          respond(.error(500, error.localizedDescription), method: head.method, path: head.path)
          return true
        }
        return writeUpload(parser.takeBufferedBody())
      }
      if let limit = handler.maxBufferedBodyBytes(for: head) {
        parser.maxBufferedBodyBytes = limit
      }
      return handleEvent(parser.feed(Data()))
    case .complete(let req):
      responding = true
      let handler = self.handler
      let peerIP = self.peerIP
      Task {
        let response = await handler.handle(req, peerIP: peerIP)
        self.queue.async { self.respond(response, method: req.method, path: req.path) }
      }
      return true
    }
  }

  private func writeUpload(_ data: Data) -> Bool {
    guard var u = upload else { return false }
    let chunk = Int64(data.count) > u.remaining ? data.prefix(Int(u.remaining)) : data
    if !chunk.isEmpty {
      do {
        try u.handle.write(contentsOf: chunk)
      } catch {
        try? u.handle.close()
        handler.abortStreamingUpload(url: u.url)
        upload = nil
        respond(
          .error(500, "Write failed: \(error.localizedDescription)"),
          method: currentHead?.method ?? "POST", path: currentHead?.path ?? "/api/upload")
        return true
      }
      u.remaining -= Int64(chunk.count)
    }
    upload = u
    guard u.remaining <= 0 else { return true }
    try? u.handle.close()
    upload = nil
    responding = true
    let url = u.url
    let handler = self.handler
    let method = currentHead?.method ?? "POST"
    let path = currentHead?.path ?? "/api/upload"
    Task {
      let response = await handler.finishStreamingUpload(url: url)
      self.queue.async { self.respond(response, method: method, path: path) }
    }
    return true
  }

  // MARK: Send

  private func respond(_ response: HTTPResponse, method: String, path: String) {
    guard !closed else { return }
    responding = true
    var r = response
    r.headers["Connection"] = "close"
    log("\(method) \(path) \(r.status)")
    let head = r.serializeHead()
    if r.omitBody {
      sendFinal(head)
      return
    }
    switch r.body {
    case .data(let d):
      sendFinal(head + d)
    case .file(let url, let range):
      let size = r.contentLength
      let start = range?.lowerBound ?? 0
      guard size > 0 else {
        sendFinal(head)
        return
      }
      do {
        let fh = try FileHandle(forReadingFrom: url)
        try fh.seek(toOffset: UInt64(start))
        outFile = fh
      } catch {
        // Headers not sent yet: degrade to an error response.
        let err = HTTPResponse.error(404, "File unavailable")
        sendFinal(err.serializeHead() + err.bodyData())
        return
      }
      connection.send(
        content: head,
        completion: .contentProcessed { [weak self] error in
          guard let self else { return }
          if error != nil {
            self.close()
            return
          }
          self.sendNextChunk(remaining: size)
        })
    }
  }

  private func sendNextChunk(remaining: Int64) {
    guard !closed, let fh = outFile else { return }
    if remaining <= 0 {
      finishFile()
      return
    }
    let want = Int(min(Int64(LanStudioServer.chunkSize), remaining))
    let chunk: Data
    do {
      chunk = try fh.read(upToCount: want) ?? Data()
    } catch {
      close()
      return
    }
    if chunk.isEmpty {
      // File shrank underneath us; Content-Length can no longer be honored.
      close()
      return
    }
    touch()
    connection.send(
      content: chunk,
      completion: .contentProcessed { [weak self] error in
        guard let self else { return }
        if error != nil {
          self.close()
          return
        }
        self.sendNextChunk(remaining: remaining - Int64(chunk.count))
      })
  }

  private func finishFile() {
    try? outFile?.close()
    outFile = nil
    sendFinal(Data())
  }

  /// Sends the last bytes, half-closes, then tears the connection down.
  private func sendFinal(_ data: Data) {
    connection.send(
      content: data.isEmpty ? nil : data, contentContext: .finalMessage, isComplete: true,
      completion: .contentProcessed { [weak self] _ in
        guard let self else { return }
        self.finalSent = true
        if self.peerClosed {
          self.close()
          return
        }
        // Normally the client closes its side once it has read the response
        // (seen as EOF in `receive`); this is only a fallback.
        self.queue.asyncAfter(deadline: .now() + 2) { self.close() }
      })
  }

  // MARK: Lifecycle

  private func touch() {
    idleTimer?.cancel()
    let item = DispatchWorkItem { [weak self] in self?.close() }
    idleTimer = item
    queue.asyncAfter(deadline: .now() + LanStudioServer.idleTimeout, execute: item)
  }

  private func close() {
    guard !closed else { return }
    closed = true
    idleTimer?.cancel()
    idleTimer = nil
    if let u = upload {
      try? u.handle.close()
      handler.abortStreamingUpload(url: u.url)
      upload = nil
    }
    try? outFile?.close()
    outFile = nil
    connection.stateUpdateHandler = nil
    connection.cancel()
    onClose(self)
  }
}

// MARK: - LAN address

public enum LanAddress {
  /// One up, non-loopback local interface address (scope ID stripped).
  public struct InterfaceAddress: Equatable, Sendable {
    public var name: String
    public var address: String
    public var netmask: String
    public var isIPv6: Bool

    public init(name: String, address: String, netmask: String, isIPv6: Bool) {
      self.name = name
      self.address = address
      self.netmask = netmask
      self.isIPv6 = isIPv6
    }
  }

  /// Best LAN IPv4 address: Wi-Fi (`en0`) first, then the Personal Hotspot
  /// bridge, then other `en*` interfaces. Skips loopback, link-local
  /// (169.254/16), cellular (`pdp_ip*`) and tunnels.
  public static func currentIPv4() -> String? {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return nil }
    defer { freeifaddrs(head) }
    var found: [(name: String, ip: String)] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let ptr = cursor {
      defer { cursor = ptr.pointee.ifa_next }
      let flags = Int32(bitPattern: UInt32(ptr.pointee.ifa_flags))
      guard let sa = ptr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
        flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0
      else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let rc = getnameinfo(
        sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
      guard rc == 0 else { continue }
      let ip = host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
      let name = String(cString: ptr.pointee.ifa_name)
      if ip.hasPrefix("169.254.") { continue }
      found.append((name, ip))
    }
    func rank(_ name: String) -> Int {
      if name == "en0" { return 0 }
      if name.hasPrefix("bridge") { return 1 }
      if name.hasPrefix("en") { return 2 }
      if name.hasPrefix("pdp_ip") || name.hasPrefix("utun") || name.hasPrefix("ipsec")
        || name.hasPrefix("awdl") || name.hasPrefix("llw")
      {
        return 9
      }
      return 5
    }
    return found.filter { rank($0.name) < 9 }.min { rank($0.name) < rank($1.name) }?.ip
  }

  /// `http://host:port/` using `host` or the current LAN IPv4.
  public static func studioURL(port: UInt16, host: String? = nil) -> URL? {
    guard let h = host ?? currentIPv4() else { return nil }
    return URL(string: "http://\(h):\(port)/")
  }

  /// Interfaces that can carry local LAN traffic (Wi-Fi, Ethernet, Personal Hotspot), excluding VPN
  /// tunnels, IPsec, AWDL/LLW, cellular, and loopback.
  public static func isLanInterfaceName(_ name: String) -> Bool {
    guard !name.isEmpty else { return false }
    for prefix in ["utun", "ipsec", "awdl", "llw", "pdp_ip", "lo", "gif", "stf", "anpi"]
    where name.hasPrefix(prefix) {
      return false
    }
    return true
  }

  /// Up, non-loopback IPv4 and IPv6 interface addresses.
  public static func localInterfaces() -> [InterfaceAddress] {
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
    defer { freeifaddrs(ifaddr) }
    var out: [InterfaceAddress] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let cur = cursor {
      defer { cursor = cur.pointee.ifa_next }
      let flags = Int32(bitPattern: UInt32(cur.pointee.ifa_flags))
      guard let sa = cur.pointee.ifa_addr, (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0
      else { continue }
      let family = Int32(sa.pointee.sa_family)
      guard family == AF_INET || family == AF_INET6 else { continue }
      let isV6 = family == AF_INET6
      // Read sin_addr / sin6_addr bytes directly because netmask sockaddrs may omit
      // trailing zero bytes (short sa_len), which getnameinfo rejects.
      func numeric(_ addr: UnsafeMutablePointer<sockaddr>?, clearKameScope: Bool) -> String {
        guard let addr else { return "" }
        let offset = isV6 ? 8 : 4
        let count = isV6 ? 16 : 4
        let avail = max(0, min(count, Int(addr.pointee.sa_len) - offset))
        var bytes = [UInt8](repeating: 0, count: count)
        let raw = UnsafeRawPointer(addr)
        for i in 0..<avail { bytes[i] = raw.load(fromByteOffset: offset + i, as: UInt8.self) }
        if clearKameScope, isV6, bytes[0] == 0xFE, (bytes[1] & 0xC0) == 0x80 {
          // Strip KAME embedded interface scope ID from bytes 2-3 of link-local IPv6.
          bytes[2] = 0
          bytes[3] = 0
        }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let ok = bytes.withUnsafeBytes { src in
          inet_ntop(family, src.baseAddress, &buf, socklen_t(buf.count)) != nil
        }
        return ok ? String(cString: buf) : ""
      }
      let address = numeric(sa, clearKameScope: true)
      guard !address.isEmpty else { continue }
      out.append(
        InterfaceAddress(
          name: String(cString: cur.pointee.ifa_name), address: address,
          netmask: numeric(cur.pointee.ifa_netmask, clearKameScope: false), isIPv6: isV6))
    }
    return out
  }

  /// Parses a strict dotted-quad IPv4 literal into 4 octets without DNS lookup.
  public static func ipv4Octets(_ s: String) -> [UInt8]? {
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var out: [UInt8] = []
    out.reserveCapacity(4)
    for part in parts {
      guard !part.isEmpty, part.count <= 3,
        part.allSatisfy({ $0.isASCII && $0.isNumber }),
        !(part.count > 1 && part.first == "0"),
        let value = UInt8(part)
      else { return nil }
      out.append(value)
    }
    return out
  }

  /// Parses an IPv6 literal (with optional `[...]` brackets and `%scope` / `%25scope` zone ID) into
  /// 16 network-order bytes without DNS lookup.
  public static func ipv6Bytes(_ raw: String) -> [UInt8]? {
    var s = raw.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("["), s.hasSuffix("]") { s = String(s.dropFirst().dropLast()) }
    guard let base = strippingZoneID(s), base.contains(":") else { return nil }
    var addr = in6_addr()
    guard inet_pton(AF_INET6, base, &addr) == 1 else { return nil }
    return withUnsafeBytes(of: &addr) { Array($0) }
  }

  /// True when an incoming `NWConnection.endpoint` originates from an allowed LAN or loopback peer
  /// IP address. Non-`.hostPort` endpoints are rejected fail-closed.
  public static func isAllowedPeerEndpoint(
    _ endpoint: NWEndpoint, interfaces: [InterfaceAddress]? = nil
  ) -> Bool {
    guard case .hostPort(let host, _) = endpoint else { return false }
    switch host {
    case .ipv4(let addr):
      return isAllowedIPv4(Array(addr.rawValue))
    case .ipv6(let addr):
      return isAllowedIPv6(Array(addr.rawValue), interfaces: interfaces)
    case .name(let name, _):
      return isAllowedPeerIP(name, interfaces: interfaces)
    @unknown default:
      return false
    }
  }

  /// True when `rawHost` is an allowed LAN or loopback IP literal:
  /// - IPv4 loopback (`127.0.0.0/8`), RFC 1918 (`10/8`, `172.16/12`, `192.168/16`), and IPv4
  ///   link-local (`169.254/16`)
  /// - IPv4-mapped IPv6 (`::ffff:...`) matching the same IPv4 ranges
  /// - IPv6 loopback (`::1`), link-local (`fe80::/10`), ULA (`fc00::/7`), or an address on the
  ///   on-link IPv6 subnet of a local Wi-Fi / Ethernet / Hotspot interface.
  public static func isAllowedPeerIP(
    _ rawHost: String, interfaces: [InterfaceAddress]? = nil
  ) -> Bool {
    var s = rawHost.trimmingCharacters(in: .whitespaces)
    guard !s.isEmpty else { return false }
    if s.hasPrefix("["), s.hasSuffix("]") { s = String(s.dropFirst().dropLast()) }
    if let octets = ipv4Octets(s) {
      return isAllowedIPv4(octets)
    }
    if let bytes = ipv6Bytes(s) {
      return isAllowedIPv6(bytes, interfaces: interfaces)
    }
    return false
  }

  /// True when `ip` lies on the IPv6 subnet of a local LAN interface (e.g. Wi-Fi `/64` home
  /// broadband IPv6). Cellular and tunnel interfaces never match.
  public static func isOnLocalIPv6Subnet(_ ip: String, interfaces: [InterfaceAddress]) -> Bool {
    guard let peer = ipv6Bytes(ip), !isIPv4MappedIPv6(peer),
      !peer.allSatisfy({ $0 == 0 }), peer[0] != 0xFF
    else { return false }
    return isOnLocalIPv6Subnet(peer, interfaces: interfaces)
  }

  /// Canonicalized HTTP authority (`host` + effective TCP `port`, defaulting to `80` for HTTP).
  public struct CanonicalHostAuthority: Sendable, Equatable {
    public var host: String
    public var port: UInt16
    public var isIPv6: Bool

    public init(host: String, port: UInt16, isIPv6: Bool) {
      self.host = host
      self.port = port
      self.isIPv6 = isIPv6
    }
  }

  /// Extracts a canonical peer IP string from an `NWEndpoint`, stripping port and interface scope
  /// and normalizing IPv4-mapped IPv6 (`::ffff:192.168.1.5`) to dotted-quad IPv4 (`192.168.1.5`).
  public static func canonicalPeerIP(_ endpoint: NWEndpoint) -> String? {
    guard case .hostPort(let host, _) = endpoint else { return nil }
    switch host {
    case .ipv4(let addr):
      return formatIPv4(Array(addr.rawValue))
    case .ipv6(let addr):
      return formatCanonicalPeerIPv6(Array(addr.rawValue))
    case .name(let name, _):
      return canonicalPeerIP(name)
    @unknown default:
      return nil
    }
  }

  /// Normalizes an IP literal (with optional brackets, `:port`, or `%scope` / `%25scope` zone ID)
  /// to a canonical peer IP string. IPv4-mapped IPv6 addresses collapse to their dotted-quad IPv4
  /// representation so IPv4 and dual-stack clients share the same rate-limit bucket.
  public static func canonicalPeerIP(_ rawHost: String) -> String? {
    var s = rawHost.trimmingCharacters(in: .whitespaces)
    guard !s.isEmpty else { return nil }
    if s.hasPrefix("[") {
      guard let close = s.firstIndex(of: "]") else { return nil }
      let inner = String(s[s.index(after: s.startIndex)..<close])
      let rest = s[s.index(after: close)...]
      if !rest.isEmpty {
        guard rest.hasPrefix(":"), parseValidPort(rest.dropFirst()) != nil else { return nil }
      }
      s = inner
    } else if s.filter({ $0 == ":" }).count == 1, let colon = s.firstIndex(of: ":") {
      let portPart = s[s.index(after: colon)...]
      guard parseValidPort(portPart) != nil else { return nil }
      s = String(s[..<colon])
    }
    if let octets = ipv4Octets(s) {
      return formatIPv4(octets)
    }
    if let bytes = ipv6Bytes(s) {
      return formatCanonicalPeerIPv6(bytes)
    }
    return nil
  }

  /// Parses and validates an HTTP `Host` (or URI authority) without DNS lookups, returning its
  /// canonical lowercase host and effective port (default `80`).
  public static func canonicalHostAuthority(
    _ authority: String, requireIPv6Brackets: Bool = false, interfaces: [InterfaceAddress]? = nil
  ) -> CanonicalHostAuthority? {
    let trimmed = authority.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    guard !trimmed.isEmpty,
      !trimmed.unicodeScalars.contains(where: {
        $0.value <= 0x20 || $0.value == 0x7F || $0 == "/" || $0 == "\\" || $0 == "@"
          || $0 == "?" || $0 == "#" || $0 == ","
      })
    else { return nil }

    if trimmed.hasPrefix("[") {
      guard let close = trimmed.firstIndex(of: "]") else { return nil }
      let inner = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
      let rest = trimmed[trimmed.index(after: close)...]
      let port: UInt16
      if rest.isEmpty {
        port = 80
      } else {
        guard rest.hasPrefix(":"), let parsed = parseValidPort(rest.dropFirst()) else {
          return nil
        }
        port = parsed
      }
      guard let (bytes, zone) = parseIPv6WithZone(inner),
        isAllowedIPv6(bytes, interfaces: interfaces),
        let canonical = formatIPv6(bytes)
      else { return nil }
      let host = zone.map { "\(canonical)%\($0)" } ?? canonical
      return CanonicalHostAuthority(host: host, port: port, isIPv6: true)
    }

    guard !trimmed.contains("["), !trimmed.contains("]") else { return nil }

    let colonCount = trimmed.reduce(0) { $0 + ($1 == ":" ? 1 : 0) }
    if colonCount >= 2 {
      guard !requireIPv6Brackets,
        let (bytes, zone) = parseIPv6WithZone(trimmed),
        isAllowedIPv6(bytes, interfaces: interfaces),
        let canonical = formatIPv6(bytes)
      else { return nil }
      let host = zone.map { "\(canonical)%\($0)" } ?? canonical
      return CanonicalHostAuthority(host: host, port: 80, isIPv6: true)
    }

    let hostPart: String
    let port: UInt16
    if colonCount == 1, let colon = trimmed.firstIndex(of: ":") {
      let portPart = trimmed[trimmed.index(after: colon)...]
      guard let parsed = parseValidPort(portPart) else { return nil }
      hostPart = String(trimmed[..<colon])
      port = parsed
    } else {
      hostPart = trimmed
      port = 80
    }
    guard !hostPart.isEmpty else { return nil }
    if isAllowedLocalHostname(hostPart) {
      return CanonicalHostAuthority(host: hostPart.lowercased(), port: port, isIPv6: false)
    }
    if let octets = ipv4Octets(hostPart), isAllowedIPv4(octets), let formatted = formatIPv4(octets)
    {
      return CanonicalHostAuthority(host: formatted, port: port, isIPv6: false)
    }
    return nil
  }

  /// Validates an HTTP `Host` header (or `Origin` authority) without performing DNS lookups. Allows
  /// LAN/loopback IPv4/IPv6 literals (with optional `:port` and bracketed `[IPv6]:port`),
  /// `localhost`, `*.localhost`, and `*.local` (case-insensitive).
  public static func isAllowedHostAuthority(
    _ authority: String, interfaces: [InterfaceAddress]? = nil
  ) -> Bool {
    canonicalHostAuthority(authority, requireIPv6Brackets: false, interfaces: interfaces) != nil
  }

  /// Alias for `isAllowedHostAuthority(_:interfaces:)`.
  public static func isAllowedHost(
    _ host: String, interfaces: [InterfaceAddress]? = nil
  ) -> Bool {
    isAllowedHostAuthority(host, interfaces: interfaces)
  }

  /// Validates an HTTP `Origin` header on mutating requests. Rejects `"null"`, non-`http://`
  /// schemes (including `https://`), and any origin whose authority is not an allowed
  /// LAN/localhost/`.local` host.
  public static func isAllowedOrigin(
    _ origin: String, interfaces: [InterfaceAddress]? = nil
  ) -> Bool {
    parseHTTPOriginAuthority(origin, interfaces: interfaces) != nil
  }

  /// Strict same-origin check comparing an `Origin` header against `Host`: requires `http://`
  /// scheme ONLY, an allowed LAN/local host, and exact canonicalized host + port parity.
  public static func isSameOrigin(
    _ origin: String, host: String, interfaces: [InterfaceAddress]? = nil
  ) -> Bool {
    guard
      let expected = canonicalHostAuthority(
        host, requireIPv6Brackets: false, interfaces: interfaces),
      let actual = parseHTTPOriginAuthority(origin, interfaces: interfaces)
    else { return false }
    return actual == expected
  }

  /// Strict same-origin check comparing a `Referer` header against `Host`: requires `http://`
  /// scheme ONLY, an allowed LAN/local authority, and exact canonicalized host + port parity.
  public static func isSameOriginReferer(
    _ referer: String, host: String, interfaces: [InterfaceAddress]? = nil
  ) -> Bool {
    guard
      let expected = canonicalHostAuthority(
        host, requireIPv6Brackets: false, interfaces: interfaces),
      let actual = parseHTTPRefererAuthority(referer, interfaces: interfaces)
    else { return false }
    return actual == expected
  }

  // MARK: Private IP / Host helpers

  private static func parseHTTPOriginAuthority(
    _ origin: String, interfaces: [InterfaceAddress]?
  ) -> CanonicalHostAuthority? {
    let trimmed = origin.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    guard !trimmed.isEmpty, trimmed.lowercased() != "null",
      let sep = trimmed.range(of: "://")
    else { return nil }
    let scheme = trimmed[..<sep.lowerBound].lowercased()
    guard scheme == "http" else { return nil }
    let authority = String(trimmed[sep.upperBound...])
    return canonicalHostAuthority(authority, requireIPv6Brackets: true, interfaces: interfaces)
  }

  private static func parseHTTPRefererAuthority(
    _ referer: String, interfaces: [InterfaceAddress]?
  ) -> CanonicalHostAuthority? {
    let trimmed = referer.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    guard !trimmed.isEmpty,
      !trimmed.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }),
      let sep = trimmed.range(of: "://")
    else { return nil }
    let scheme = trimmed[..<sep.lowerBound].lowercased()
    guard scheme == "http" else { return nil }
    let rest = trimmed[sep.upperBound...]
    let end = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
    let authority = String(rest[..<end])
    return canonicalHostAuthority(authority, requireIPv6Brackets: true, interfaces: interfaces)
  }

  private static func parseIPv6WithZone(_ raw: String) -> (bytes: [UInt8], zone: String?)? {
    guard let (base, zone) = splitZoneID(raw), base.contains(":") else { return nil }
    var addr = in6_addr()
    guard inet_pton(AF_INET6, base, &addr) == 1 else { return nil }
    let bytes = withUnsafeBytes(of: &addr) { Array($0) }
    return (bytes, zone)
  }

  private static func splitZoneID(_ s: String) -> (base: String, zone: String?)? {
    guard let pct = s.firstIndex(of: "%") else { return (s, nil) }
    let base = String(s[..<pct])
    var zone = s[s.index(after: pct)...]
    if zone.hasPrefix("25") && zone.count > 2 {
      zone = zone.dropFirst(2)
    }
    guard !base.isEmpty, !zone.isEmpty,
      zone.unicodeScalars.allSatisfy({
        ($0.value >= 0x30 && $0.value <= 0x39)
          || ($0.value >= 0x41 && $0.value <= 0x5A)
          || ($0.value >= 0x61 && $0.value <= 0x7A)
          || $0 == "-" || $0 == "_" || $0 == "."
      })
    else { return nil }
    return (base, String(zone))
  }

  private static func strippingZoneID(_ s: String) -> String? {
    splitZoneID(s)?.base
  }

  private static func formatIPv4(_ o: [UInt8]) -> String? {
    guard o.count == 4 else { return nil }
    return "\(o[0]).\(o[1]).\(o[2]).\(o[3])"
  }

  private static func formatIPv6(_ bytes: [UInt8]) -> String? {
    guard bytes.count == 16 else { return nil }
    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    let ok = bytes.withUnsafeBytes { src in
      inet_ntop(AF_INET6, src.baseAddress, &buf, socklen_t(buf.count)) != nil
    }
    return ok ? String(cString: buf).lowercased() : nil
  }

  private static func formatCanonicalPeerIPv6(_ bytes: [UInt8]) -> String? {
    guard bytes.count == 16 else { return nil }
    if isIPv4MappedIPv6(bytes) {
      return formatIPv4(Array(bytes[12..<16]))
    }
    return formatIPv6(bytes)
  }

  private static func isAllowedIPv4(_ o: [UInt8]) -> Bool {
    guard o.count == 4 else { return false }
    switch (o[0], o[1]) {
    case (127, _): return true
    case (10, _): return true
    case (172, 16...31): return true
    case (192, 168): return true
    case (169, 254): return true
    default: return false
    }
  }

  private static func isIPv4MappedIPv6(_ bytes: [UInt8]) -> Bool {
    guard bytes.count == 16 else { return false }
    return (0..<10).allSatisfy { bytes[$0] == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
  }

  private static func isAllowedIPv6(_ bytes: [UInt8], interfaces: [InterfaceAddress]?) -> Bool {
    guard bytes.count == 16 else { return false }
    if bytes.allSatisfy({ $0 == 0 }) || bytes[0] == 0xFF { return false }
    if isIPv4MappedIPv6(bytes) {
      return isAllowedIPv4(Array(bytes[12..<16]))
    }
    if (0..<15).allSatisfy({ bytes[$0] == 0 }) && bytes[15] == 1 { return true }
    if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
    if (bytes[0] & 0xFE) == 0xFC { return true }
    return isOnLocalIPv6Subnet(bytes, interfaces: interfaces ?? localInterfaces())
  }

  private static func isOnLocalIPv6Subnet(_ peer: [UInt8], interfaces: [InterfaceAddress]) -> Bool {
    for iface in interfaces where iface.isIPv6 && isLanInterfaceName(iface.name) {
      guard let addr = ipv6Bytes(iface.address),
        let mask = ipv6Bytes(iface.netmask),
        !addr.allSatisfy({ $0 == 0 }),
        addr[0] != 0xFF,
        !isIPv4MappedIPv6(addr),
        mask[0] == 0xFF && mask[1] == 0xFF
      else { continue }
      if (0..<16).allSatisfy({ (peer[$0] & mask[$0]) == (addr[$0] & mask[$0]) }) {
        return true
      }
    }
    return false
  }

  private static func parseValidPort(_ port: Substring) -> UInt16? {
    guard !port.isEmpty, port.count <= 5,
      port.first != "0",
      port.allSatisfy({ $0.isASCII && $0.isNumber }),
      let value = UInt16(port), value > 0
    else { return nil }
    return value
  }

  private static func isAllowedLocalHostname(_ host: String) -> Bool {
    var name = host.lowercased()
    if name.hasSuffix(".") { name.removeLast() }
    guard !name.isEmpty, name.count <= 253 else { return false }
    if name == "localhost" { return true }
    let prefix: Substring
    if name.hasSuffix(".localhost") {
      prefix = name.dropLast(".localhost".count)
    } else if name.hasSuffix(".local") {
      prefix = name.dropLast(".local".count)
    } else {
      return false
    }
    guard !prefix.isEmpty else { return false }
    let labels = prefix.split(separator: ".", omittingEmptySubsequences: false)
    return labels.allSatisfy { label in
      guard !label.isEmpty, label.count <= 63,
        label.first != "-", label.last != "-"
      else { return false }
      return label.unicodeScalars.allSatisfy {
        ($0.value >= 0x30 && $0.value <= 0x39)
          || ($0.value >= 0x61 && $0.value <= 0x7A)
          || $0 == "-"
      }
    }
  }
}

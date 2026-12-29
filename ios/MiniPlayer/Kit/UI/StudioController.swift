// LAN Web Studio controller: owns the NWListener server and its request log.

import Combine
import Foundation
import SwiftUI

@MainActor
final class StudioController: ObservableObject {
  @Published private(set) var isRunning = false
  @Published private(set) var address: String?
  @Published private(set) var log: [String] = []
  @Published var errorMessage: String?

  private let store: LibraryStore
  private let scanner: LibraryScanService
  private let metadataClient: OnlineMetadataClient
  private let toneStore: TonePresetStore?
  private let onTonePresetsImported: (@Sendable (UUID?) async -> Void)?
  private let onToneArrangementsImported: (@Sendable ([String]) async -> Void)?
  private var server: LanStudioServer?
  private var scopedRoots: [URL] = []

  init(
    store: LibraryStore, scanner: LibraryScanService, metadataClient: OnlineMetadataClient,
    toneStore: TonePresetStore? = nil,
    onTonePresetsImported: (@Sendable (UUID?) async -> Void)? = nil,
    onToneArrangementsImported: (@Sendable ([String]) async -> Void)? = nil
  ) {
    self.store = store
    self.scanner = scanner
    self.metadataClient = metadataClient
    self.toneStore = toneStore
    self.onTonePresetsImported = onTonePresetsImported
    self.onToneArrangementsImported = onToneArrangementsImported
  }

  var port: UInt16 { store.settings.lanPort }

  var uploadsDirectory: URL {
    scanner.documentsURL.appendingPathComponent("Uploads", isDirectory: true)
  }

  func start() {
    guard server == nil else { return }
    try? FileManager.default.createDirectory(
      at: uploadsDirectory, withIntermediateDirectories: true)
    // Hold security scopes of bookmarked folders while serving streams.
    for root in store.roots where root.id != LibraryRoot.documentsID {
      if let url = scanner.rootURL(root), url.startAccessingSecurityScopedResource() {
        scopedRoots.append(url)
      }
    }
    let scanner = self.scanner
    let client = self.metadataClient
    let handler = LanAPIHandler(
      store: store, uploadsDirectory: uploadsDirectory,
      fileResolver: { track in scanner.fileURL(for: track) },
      artworkResolver: { track in scanner.artworkURL(for: track) },
      onUploadCompleted: { url in await scanner.importDocumentsFile(url) },
      candidateProvider: { track in await client.searchCandidates(for: MetadataQuery.from(track)) },
      toneStore: toneStore,
      onTonePresetsImported: onTonePresetsImported,
      onToneArrangementsImported: onToneArrangementsImported)
    let server = LanStudioServer(handler: handler, port: port)
    server.onRequestLogged = { [weak self] line in
      Task { @MainActor in self?.appendLog(line) }
    }
    // Bind failures (e.g. port in use) arrive asynchronously.
    server.onStateChange = { [weak self] state in
      Task { @MainActor in self?.handle(state) }
    }
    do {
      try server.start()
      self.server = server
      isRunning = true
      address =
        LanAddress.studioURL(port: server.port ?? port)?.absoluteString
        ?? "http://<iPhone Wi-Fi IP>:\(port)/"
      errorMessage = nil
      VibeDiagnosticLog.shared.log(
        "LAN", "studio started port=\(server.port ?? port) pinSet=\(store.settings.lanPin != nil)")
    } catch {
      errorMessage = L10n.f(.studioStartError, Int(port), error.localizedDescription)
      VibeDiagnosticLog.shared.log(
        "LAN", "studio start failed port=\(port) error=\(error.localizedDescription)")
      releaseScopes()
    }
  }

  func stop() {
    if server != nil || isRunning {
      VibeDiagnosticLog.shared.log("LAN", "studio stopped")
    }
    server?.stop()
    server = nil
    isRunning = false
    address = nil
    releaseScopes()
  }

  func restart() {
    stop()
    start()
  }

  func setPin(_ pin: String?) {
    store.updateSettings { $0.lanPin = pin?.nonBlank }
    server?.handler.resetPinLockouts()
    objectWillChange.send()
  }

  func setPort(_ port: UInt16) {
    store.updateSettings { $0.lanPort = port }
    if isRunning { restart() }
  }

  private func handle(_ state: LanStudioServer.State) {
    switch state {
    case .running(let p):
      isRunning = true
      address =
        LanAddress.studioURL(port: p)?.absoluteString ?? "http://<iPhone Wi-Fi IP>:\(p)/"
      errorMessage = nil
    case .failed(let message):
      errorMessage = L10n.f(.studioStoppedError, message)
      VibeDiagnosticLog.shared.log("LAN", "studio failed error=\(message)")
      server?.stop()
      server = nil
      isRunning = false
      address = nil
      releaseScopes()
    case .stopped:
      isRunning = false
      address = nil
    case .starting:
      break
    }
  }

  private func appendLog(_ line: String) {
    log.insert(line, at: 0)
    if log.count > 100 { log.removeLast(log.count - 100) }
    if line.contains(" 401 ") || line.contains(" 403 ") || line.contains(" 429 ")
      || line.hasSuffix(" 401") || line.hasSuffix(" 403") || line.hasSuffix(" 429")
    {
      VibeDiagnosticLog.shared.log("LAN", "auth reject: \(line)")
    }
  }

  private func releaseScopes() {
    for u in scopedRoots { u.stopAccessingSecurityScopedResource() }
    scopedRoots.removeAll()
  }
}

// Settings (本地媒体库与无线连接 / 本地缓存 / 关于与反馈), PC LAN Web Studio,
// Agent feedback composer, stage-then-save metadata editor (single & batch),
// and media file details sheet — styled in Concept C Luminous Glass with zero
// stock confirmationDialog / alert popups.

import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Settings

struct SettingsView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var modals: LuminousModalPresenter
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @State private var cacheBytes: Int64?
  @State private var showFeedback = false
  @State private var exportingDiagnostics = false
  @State private var diagnosticLogShareItem: ShareFileItem?

  var body: some View {
    let lang = model.resolvedLanguage
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)

        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            // Section 1: Language
            VStack(alignment: .leading, spacing: 8) {
              sectionHeader(L10n.t(.settingsLanguageSection, language: lang))
              VStack(spacing: 0) {
                ForEach(Array(AppLanguage.allCases.enumerated()), id: \.element.id) { idx, option in
                  let selected = model.settings.language == option
                  Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.setLanguage(option)
                  } label: {
                    HStack(spacing: 12) {
                      if idx == 0 {
                        iconBadge("globe", tint: LuminousPalette.coral)
                      } else {
                        Color.clear.frame(width: 34, height: 34)
                          .overlay {
                            Image(systemName: "character.bubble")
                              .font(.system(size: 14, weight: .semibold))
                              .foregroundStyle(
                                selected
                                  ? LuminousPalette.accentText(scheme)
                                  : LuminousPalette.inkMuted(scheme))
                          }
                      }
                      Text(option.pickerLabel(in: lang))
                        .font(.subheadline.weight(selected ? .bold : .medium))
                        .foregroundStyle(
                          selected
                            ? LuminousPalette.accentText(scheme)
                            : LuminousPalette.inkPrimary(scheme))
                      Spacer()
                      if selected {
                        Image(systemName: "checkmark.circle.fill")
                          .font(.system(size: 17, weight: .semibold))
                          .foregroundStyle(LuminousPalette.coral)
                      }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  if idx < AppLanguage.allCases.count - 1 {
                    Divider().overlay(LuminousPalette.glassBorder(scheme))
                  }
                }
              }
              .luminousCard(cornerRadius: 20)

              Text(L10n.t(.settingsLanguageFooter, language: lang))
                .font(.caption)
                .foregroundStyle(LuminousPalette.inkMuted(scheme))
                .padding(.horizontal, 6)
            }

            // Section 2: Library & Wireless
            VStack(alignment: .leading, spacing: 8) {
              sectionHeader(L10n.t(.settingsLibrarySection, language: lang))
              VStack(spacing: 0) {
                NavigationLink {
                  StudioView()
                    .environmentObject(model)
                    .environmentObject(model.studio)
                } label: {
                  HStack(spacing: 12) {
                    iconBadge("desktopcomputer", tint: LuminousPalette.coral)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(L10n.t(.settingsWebStudioTitle, language: lang))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                      Text(L10n.t(.settingsWebStudioSubtitle, language: lang))
                        .font(.caption2)
                        .foregroundStyle(LuminousPalette.inkMuted(scheme))
                    }
                    Spacer()
                    if model.studio.isRunning {
                      BadgePill(
                        text: L10n.t(.settingsRunningBadge, language: lang),
                        tint: LuminousPalette.emerald)
                    }
                    Image(systemName: "chevron.right")
                      .font(.caption.weight(.semibold))
                      .foregroundStyle(LuminousPalette.inkMuted(scheme))
                  }
                  .padding(.horizontal, 14)
                  .padding(.vertical, 12)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().overlay(LuminousPalette.glassBorder(scheme))

                settingsToggleRow(
                  title: L10n.t(.settingsRescanOnLaunch, language: lang),
                  isOn: model.settings.rescanOnLaunch
                ) {
                  model.updateSettings { $0.rescanOnLaunch.toggle() }
                }

                Divider().overlay(LuminousPalette.glassBorder(scheme))

                settingsToggleRow(
                  title: L10n.t(.settingsAutoDetectBpm, language: lang),
                  isOn: model.settings.autoDetectBPM
                ) {
                  model.updateSettings { $0.autoDetectBPM.toggle() }
                }
              }
              .luminousCard(cornerRadius: 20)

              Text(L10n.t(.settingsLibraryFooter, language: lang))
                .font(.caption)
                .foregroundStyle(LuminousPalette.inkMuted(scheme))
                .padding(.horizontal, 6)
            }

            // Section 3: Local Cache
            VStack(alignment: .leading, spacing: 8) {
              sectionHeader(L10n.t(.settingsCacheSection, language: lang))
              HStack(spacing: 12) {
                iconBadge("internaldrive", tint: LuminousPalette.indigo)
                VStack(alignment: .leading, spacing: 2) {
                  Text(L10n.t(.settingsCacheTitle, language: lang))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                  Text(
                    cacheBytes.map {
                      L10n.f(.settingsCacheUsed, language: lang, AppModel.formatByteSize($0))
                    } ?? L10n.t(.settingsCacheCalculating, language: lang)
                  )
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
                }
                Spacer()
                Button {
                  presentClearCacheConfirm()
                } label: {
                  Text(L10n.t(.settingsCacheClearButton, language: lang))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(LuminousPalette.crimson)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(LuminousPalette.crimson.opacity(0.14)))
                    .overlay {
                      Capsule().strokeBorder(LuminousPalette.crimson.opacity(0.32), lineWidth: 0.75)
                    }
                }
                .buttonStyle(.plain)
                .disabled(cacheBytes == 0)
                .opacity(cacheBytes == 0 ? 0.42 : 1)
              }
              .padding(14)
              .luminousCard(cornerRadius: 20)
            }

            // Section 4: About & Feedback
            VStack(alignment: .leading, spacing: 8) {
              sectionHeader(L10n.t(.settingsAboutSection, language: lang))
              VStack(spacing: 0) {
                HStack(spacing: 12) {
                  PlayBrandPickMark(size: 28)
                    .frame(width: 34, height: 34)
                  Text(L10n.t(.settingsVersion, language: lang))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                  Spacer()
                  Text("\(AppInfo.version) (\(AppInfo.build))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(LuminousPalette.inkMuted(scheme))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider().overlay(LuminousPalette.glassBorder(scheme))

                Button {
                  guard !exportingDiagnostics else { return }
                  exportingDiagnostics = true
                  Task {
                    let url = await model.exportDiagnosticLogFile()
                    exportingDiagnostics = false
                    if let url { diagnosticLogShareItem = ShareFileItem(url: url) }
                  }
                } label: {
                  HStack(spacing: 12) {
                    iconBadge("waveform.path.ecg", tint: LuminousPalette.indigo)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(L10n.t(.settingsExportDiagnostics, language: lang))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                      Text(L10n.t(.settingsExportDiagnosticsSubtitle, language: lang))
                        .font(.caption2)
                        .foregroundStyle(LuminousPalette.inkMuted(scheme))
                    }
                    Spacer()
                    if exportingDiagnostics {
                      ProgressView()
                        .controlSize(.small)
                    } else {
                      Image(systemName: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LuminousPalette.inkMuted(scheme))
                    }
                  }
                  .padding(.horizontal, 14)
                  .padding(.vertical, 12)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().overlay(LuminousPalette.glassBorder(scheme))

                Button {
                  showFeedback = true
                } label: {
                  HStack(spacing: 12) {
                    iconBadge("paperplane.fill", tint: LuminousPalette.coral)
                    Text(L10n.t(.settingsSendFeedback, language: lang))
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                    Spacer()
                    Image(systemName: "chevron.right")
                      .font(.caption.weight(.semibold))
                      .foregroundStyle(LuminousPalette.inkMuted(scheme))
                  }
                  .padding(.horizontal, 14)
                  .padding(.vertical, 12)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
              }
              .luminousCard(cornerRadius: 20)
            }
          }
          .padding(16)
        }
        .scrollIndicators(.hidden)
      }
      .navigationTitle(L10n.t(.settingsTitle, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.t(.done, language: lang)) { dismiss() }.fontWeight(.semibold)
        }
      }
      .sheet(isPresented: $showFeedback) {
        AgentFeedbackSheet()
          .environment(\.appLanguage, lang)
          .environmentObject(model)
      }
      .sheet(item: $diagnosticLogShareItem) { item in
        ActivityShareSheet(items: [item.url])
      }
      .task { await refreshCacheSize() }
    }
  }

  private func presentClearCacheConfirm() {
    let lang = model.resolvedLanguage
    let sizeText =
      cacheBytes.map {
        L10n.f(.settingsCacheConfirmSize, language: lang, AppModel.formatByteSize($0))
      } ?? L10n.t(.settingsCacheConfirmPreviewTitle, language: lang)
    modals.presentConfirm(
      LuminousConfirmConfig(
        title: L10n.t(.settingsCacheConfirmTitle, language: lang),
        message: L10n.t(.settingsCacheConfirmMessage, language: lang),
        preview: LuminousModalItemPreview(
          title: L10n.t(.settingsCacheConfirmPreviewTitle, language: lang),
          subtitle: sizeText,
          systemImage: "internaldrive"),
        confirmTitle: L10n.t(.settingsCacheConfirmButton, language: lang),
        cancelTitle: L10n.t(.cancel, language: lang),
        isDestructive: true
      ) {
        model.clearCaches()
        Task { await refreshCacheSize() }
      }
    )
  }

  private func sectionHeader(_ text: String) -> some View {
    Text(text)
      .font(.caption.weight(.bold))
      .foregroundStyle(LuminousPalette.inkMuted(scheme))
      .padding(.horizontal, 6)
  }

  private func iconBadge(_ symbol: String, tint: Color) -> some View {
    ZStack {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(tint.opacity(scheme == .dark ? 0.22 : 0.14))
      Image(systemName: symbol)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(
          tint == LuminousPalette.coral ? LuminousPalette.accentText(scheme) : tint)
    }
    .frame(width: 34, height: 34)
  }

  private func settingsToggleRow(title: String, isOn: Bool, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      HStack(spacing: 12) {
        Text(title)
          .font(.subheadline.weight(.medium))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .multilineTextAlignment(.leading)
        Spacer()
        LuminousTogglePill(isOn: isOn)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func refreshCacheSize() async {
    let artwork = model.scanner.artworkDirectory
    let lyrics = LyricsStore.cachedLyricsURL(trackID: "x").deletingLastPathComponent()
    let stems = model.playback.stemEngine
    cacheBytes = await Task.detached(priority: .utility) { () -> Int64 in
      SettingsSupport.directorySize(artwork) + SettingsSupport.directorySize(lyrics)
        + WaveformExtractor.shared.cacheSizeBytes() + stems.cacheSizeBytes()
        + PlayableAudioSource.derivedCacheSizeBytes()
    }.value
  }
}

enum SettingsSupport {
  static func directorySize(_ url: URL) -> Int64 {
    guard
      let e = FileManager.default.enumerator(
        at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [])
    else { return 0 }
    var total: Int64 = 0
    for case let f as URL in e {
      let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
    }
    return total
  }
}

// MARK: - LAN Web Studio

struct StudioView: View {
  @EnvironmentObject var studio: StudioController
  @EnvironmentObject var model: AppModel
  @Environment(\.colorScheme) private var scheme
  @State private var pin = ""
  @State private var portText = ""

  var body: some View {
    let lang = model.resolvedLanguage
    ZStack {
      LuminousBackdrop(style: .library)

      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          // Server card
          VStack(alignment: .leading, spacing: 12) {
            Button {
              if studio.isRunning { studio.stop() } else { studio.start() }
            } label: {
              HStack(spacing: 12) {
                ZStack {
                  RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                      studio.isRunning
                        ? LuminousPalette.emerald.opacity(0.18)
                        : LuminousPalette.pillMuted(scheme))
                  Image(systemName: "wifi")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(
                      studio.isRunning
                        ? LuminousPalette.emerald
                        : LuminousPalette.inkMuted(scheme))
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                  Text(L10n.t(.studioEnableTitle, language: lang))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                  Text(
                    L10n.t(
                      studio.isRunning ? .studioRunningStatus : .studioStoppedStatus,
                      language: lang)
                  )
                  .font(.caption)
                  .foregroundStyle(
                    studio.isRunning
                      ? LuminousPalette.emerald
                      : LuminousPalette.inkMuted(scheme))
                }
                Spacer()
                LuminousTogglePill(isOn: studio.isRunning)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let address = studio.address {
              Divider().overlay(LuminousPalette.glassBorder(scheme))
              VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t(.studioOpenInBrowser, language: lang))
                  .font(.caption)
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
                Text(address)
                  .font(.headline.monospaced().weight(.bold))
                  .foregroundStyle(LuminousPalette.accentText(scheme))
                  .textSelection(.enabled)
                Button {
                  UIPasteboard.general.string = address
                  model.banner = L10n.t(.studioLinkCopiedBanner, language: lang)
                } label: {
                  Label(L10n.t(.studioCopyLink, language: lang), systemImage: "doc.on.doc")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(LuminousPalette.playGradient))
                }
                .buttonStyle(.plain)
              }
            }

            if let err = studio.errorMessage {
              Text(err).font(.caption).foregroundStyle(LuminousPalette.crimson)
            }
          }
          .padding(16)
          .luminousCard(cornerRadius: 20)

          Text(L10n.t(.studioHelpFooter, language: lang))
            .font(.caption)
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .padding(.horizontal, 6)

          // Security & Port card
          VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t(.studioSecuritySection, language: lang))
              .font(.caption.weight(.bold))
              .foregroundStyle(LuminousPalette.inkMuted(scheme))

            HStack(spacing: 10) {
              SecureField(L10n.t(.studioPinPlaceholder, language: lang), text: $pin)
                .keyboardType(.numberPad)
                .onSubmit { studio.setPin(pin) }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(
                  RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LuminousPalette.pillMuted(scheme)))
              Button(L10n.t(.studioSavePin, language: lang)) {
                studio.setPin(pin)
                model.banner = L10n.t(
                  pin.isEmpty ? .studioPinClearedBanner : .studioPinSavedBanner, language: lang)
              }
              .font(.caption.weight(.bold))
              .foregroundStyle(LuminousPalette.accentText(scheme))
              .padding(.horizontal, 12)
              .frame(height: 40)
              .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                  .fill(LuminousPalette.coral.opacity(0.15))
              )
              .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
              Text(L10n.t(.studioPortLabel, language: lang))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              TextField("8088", text: $portText)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(.subheadline.monospacedDigit())
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(
                  RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LuminousPalette.pillMuted(scheme)))
              Button(L10n.t(.studioApplyPort, language: lang)) {
                if let p = UInt16(portText), p >= 1024 {
                  studio.setPort(p)
                } else {
                  model.banner = L10n.t(.studioPortRangeError, language: lang)
                }
              }
              .font(.caption.weight(.bold))
              .foregroundStyle(LuminousPalette.accentText(scheme))
              .padding(.horizontal, 12)
              .frame(height: 40)
              .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                  .fill(LuminousPalette.coral.opacity(0.15))
              )
              .buttonStyle(.plain)
            }
          }
          .padding(16)
          .luminousCard(cornerRadius: 20)

          if !studio.log.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              Text(L10n.t(.studioActivityLog, language: lang))
                .font(.caption.weight(.bold))
                .foregroundStyle(LuminousPalette.inkMuted(scheme))
              VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(studio.log.prefix(30).enumerated()), id: \.offset) { _, line in
                  Text(line)
                    .font(.caption2.monospaced())
                    .foregroundStyle(LuminousPalette.inkSecondary(scheme))
                    .lineLimit(1)
                }
              }
              .padding(14)
              .frame(maxWidth: .infinity, alignment: .leading)
              .luminousCard(cornerRadius: 18)
            }
          }
        }
        .padding(16)
      }
      .scrollIndicators(.hidden)
    }
    .navigationTitle(L10n.t(.settingsWebStudioTitle, language: lang))
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      pin = model.settings.lanPin ?? ""
      portText = String(model.settings.lanPort)
    }
  }
}

// MARK: - Agent feedback

public enum FeedbackSupport {
  public static let appName = "Play"
  public static let appSlug = "miniplayer"
  public static let projectAlias = "play"
  public static let emailPlaceholder = VibeFeedbackStrings.placeholderEmail
  public static var defaultSummary: String { L10n.t(.feedbackDefaultSummary) }
  public static var attachmentOnlySummary: String { L10n.t(.feedbackAttachmentSummary) }
  public static let maxSummaryLength = 120

  public static func isValidEmail(_ raw: String?) -> Bool {
    VibeFeedbackPresenter.isValidEmail(raw ?? "")
  }

  public static func subject(summary: String, details: String, hasAttachment: Bool) -> String {
    "\(projectAlias): [v\(AppInfo.version)] "
      + sanitizeSummary(summary, details: details, hasAttachment: hasAttachment)
  }

  public static func sanitizeSummary(_ summary: String, details: String, hasAttachment: Bool)
    -> String
  {
    func collapse(_ s: String) -> String {
      s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
    func truncate(_ s: String, _ n: Int) -> String {
      s.count <= n ? s : String(s.prefix(n - 1)) + "…"
    }
    let c = collapse(summary)
    if !c.isEmpty { return truncate(c, maxSummaryLength) }
    if let first = details.split(whereSeparator: \.isNewline).map({ collapse(String($0)) })
      .first(where: { !$0.isEmpty })
    {
      return truncate(first, 60)
    }
    return hasAttachment ? attachmentOnlySummary : defaultSummary
  }

  public static func body(details: String, diagnostics: String?) -> String {
    var out = details.trimmingCharacters(in: .whitespacesAndNewlines)
    var metaLines = ["Project: \(projectAlias)"]
    if let diagnostics, !diagnostics.isEmpty {
      metaLines.append(diagnostics)
    }
    if !out.isEmpty { out += "\n\n" }
    out += "---\n\(L10n.t(.diagnosticsHeader))\n" + metaLines.joined(separator: "\n")
    return out
  }

  public static func mailtoURL(to: String, subject: String, body: String) -> URL? {
    VibeFeedbackPresenter.mailtoURL(to: to, subject: subject, body: body)
  }

  /// Builds the full `VibeFeedbackPayload` including up to 6 JPEG screenshots and the optional
  /// 10-minute diagnostic log `.txt` attachment (embedding `diagnosticsText` into state lines).
  public static func buildPayload(
    recipient: String,
    summary: String,
    details: String,
    diagnosticsText: String?,
    imageJPEGs: [Data],
    includeRecentLogs: Bool,
    diagnosticLog: VibeDiagnosticLog = .shared,
    includeOSLog: Bool = true
  ) async -> VibeFeedbackPayload {
    let cleanRecipient = VibeFeedbackPresenter.normalizeEmail(recipient)
    let subjectText = subject(
      summary: summary, details: details, hasAttachment: !imageJPEGs.isEmpty)
    let bodyText = body(details: details, diagnostics: diagnosticsText)

    var attachments: [VibeFeedbackAttachment] = imageJPEGs.enumerated().map { index, jpeg in
      VibeFeedbackAttachment(
        data: jpeg,
        mimeType: UTType.jpeg.preferredMIMEType ?? "image/jpeg",
        fileName: "screenshot-\(index + 1).jpg"
      )
    }

    if includeRecentLogs {
      let stateLines = (diagnosticsText ?? "")
        .split(whereSeparator: \.isNewline)
        .map { String($0) }
      let exportContext = VibeDiagnosticExportContext(
        appName: appName,
        appSlug: appSlug,
        projectAlias: projectAlias,
        appVersion: AppInfo.version,
        appBuild: AppInfo.build,
        subject: subjectText,
        userTitle: summary,
        userDescription: details,
        stateLines: stateLines
      )
      let logText = await diagnosticLog.exportRecentLogAsync(
        context: exportContext,
        includeOSLog: includeOSLog
      )
      attachments.append(
        VibeFeedbackAttachment(
          data: Data(logText.utf8),
          mimeType: UTType.plainText.preferredMIMEType ?? "text/plain",
          fileName: VibeDiagnosticLog.makeLogFileName(appSlug: appSlug)
        )
      )
    }

    return VibeFeedbackPayload(
      recipient: cleanRecipient,
      projectAlias: projectAlias,
      subject: subjectText,
      body: bodyText,
      attachments: attachments
    )
  }

  /// Writes a standalone shareable diagnostic `.txt` file
  /// (`miniplayer-ios-diag-YYYYMMDD-HHMMSS.txt`) embedding `diagnosticsText`, recent in-memory
  /// ring-buffer logs, and optional `OSLogStore`.
  public static func exportDiagnosticLogFile(
    diagnosticsText: String?,
    diagnosticLog: VibeDiagnosticLog = .shared,
    includeOSLog: Bool = true,
    directory: URL? = nil
  ) async throws -> URL {
    let stateLines = (diagnosticsText ?? "")
      .split(whereSeparator: \.isNewline)
      .map { String($0) }
    let exportContext = VibeDiagnosticExportContext(
      appName: appName,
      appSlug: appSlug,
      projectAlias: projectAlias,
      appVersion: AppInfo.version,
      appBuild: AppInfo.build,
      subject: "\(projectAlias): [v\(AppInfo.version)] Diagnostic Log",
      stateLines: stateLines
    )
    let logText = await diagnosticLog.exportRecentLogAsync(
      context: exportContext,
      includeOSLog: includeOSLog
    )
    let targetDir = directory ?? FileManager.default.temporaryDirectory
    let fileURL = targetDir.appendingPathComponent(
      VibeDiagnosticLog.makeLogFileName(appSlug: appSlug))
    try Data(logText.utf8).write(to: fileURL, options: [.atomic])
    return fileURL
  }
}

struct FeedbackImage: Identifiable {
  let id = UUID()
  let jpeg: Data
  let thumbnail: UIImage
}

struct AgentFeedbackSheet: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.dismiss) private var dismiss
  @State private var email = ""
  @State private var summary = ""
  @State private var details = ""
  @State private var includeDiagnostics = true
  @State private var includeRecentLogs = true
  @State private var pickerItems: [PhotosPickerItem] = []
  @State private var images: [FeedbackImage] = []
  @State private var loadingImages = false
  @State private var isSending = false
  @State private var statusBanner: String?
  @State private var statusIsError = false

  private var emailValid: Bool { FeedbackSupport.isValidEmail(email) }
  private var hasContent: Bool {
    summary.nonBlank != nil || details.nonBlank != nil || !images.isEmpty
  }

  private var willUseShareSheet: Bool {
    !VibeFeedbackPresenter.shared.canSendMail && (!images.isEmpty || includeRecentLogs)
  }

  var body: some View {
    let lang = model.resolvedLanguage
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)
        Form {
          if let banner = statusBanner {
            Section {
              HStack(alignment: .top, spacing: 10) {
                Image(
                  systemName: statusIsError
                    ? "exclamationmark.triangle.fill" : "doc.on.clipboard.fill"
                )
                .foregroundStyle(statusIsError ? LuminousPalette.crimson : LuminousPalette.coral)
                .padding(.top, 2)
                Text(banner)
                  .font(.footnote)
                  .foregroundStyle(.primary)
              }
              .padding(.vertical, 2)
            }
          } else if willUseShareSheet {
            Section {
              HStack(alignment: .top, spacing: 10) {
                Image(systemName: "envelope.badge.shield.half.filled")
                  .foregroundStyle(LuminousPalette.coral)
                  .padding(.top, 2)
                Text(L10n.t(.feedbackGmailPreShareNote, language: lang))
                  .font(.footnote)
                  .foregroundStyle(.secondary)
              }
              .padding(.vertical, 2)
            }
          }

          Section {
            TextField(FeedbackSupport.emailPlaceholder, text: $email)
              .keyboardType(.emailAddress)
              .textContentType(.emailAddress)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .onSubmit(persistEmail)
          } header: {
            Text(L10n.t(.feedbackEmailHeader, language: lang))
          } footer: {
            if !email.isEmpty && !emailValid {
              Text(L10n.t(.feedbackEmailInvalid, language: lang))
                .foregroundStyle(LuminousPalette.crimson)
            } else {
              Text(L10n.t(.feedbackEmailFooter, language: lang))
            }
          }

          Section(L10n.t(.feedbackSubjectHeader, language: lang)) {
            TextField(L10n.t(.feedbackSubjectPlaceholder, language: lang), text: $summary)
          }

          Section(L10n.t(.feedbackDetailsHeader, language: lang)) {
            TextField(
              L10n.t(.feedbackDetailsPlaceholder, language: lang), text: $details, axis: .vertical
            )
            .lineLimit(5...12)
          }

          Section {
            PhotosPicker(
              selection: $pickerItems,
              maxSelectionCount: max(1, 6 - images.count),
              matching: .images
            ) {
              HStack {
                Label(L10n.t(.feedbackAddImages, language: lang), systemImage: "photo.badge.plus")
                Spacer()
                if loadingImages { ProgressView() }
              }
            }
            .disabled(images.count >= 6)
            if !images.isEmpty {
              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                  ForEach(images) { img in
                    ZStack(alignment: .topTrailing) {
                      Image(uiImage: img.thumbnail)
                        .resizable().scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                      Button {
                        images.removeAll { $0.id == img.id }
                      } label: {
                        Image(systemName: "xmark.circle.fill")
                          .symbolRenderingMode(.palette)
                          .foregroundStyle(.white, .black.opacity(0.6))
                          .font(.system(size: 20))
                      }
                      .buttonStyle(.plain)
                      .padding(3)
                      .accessibilityLabel(L10n.t(.feedbackRemoveImageAccessibility, language: lang))
                    }
                  }
                }
                .padding(.vertical, 4)
              }
            }
          } footer: {
            Text(L10n.t(.feedbackImagesFooter, language: lang))
          }

          Section {
            Toggle(L10n.t(.feedbackIncludeDiagnostics, language: lang), isOn: $includeDiagnostics)
              .tint(LuminousPalette.coral)
            if includeDiagnostics {
              Text(model.diagnosticsText())
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
            Toggle(L10n.t(.feedbackIncludeRecentLogs, language: lang), isOn: $includeRecentLogs)
              .tint(LuminousPalette.coral)
          } footer: {
            Text(L10n.t(.feedbackIncludeRecentLogsFooter, language: lang))
          }
        }
        .scrollContentBackground(.hidden)
      }
      .navigationTitle(L10n.t(.settingsSendFeedback, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.t(.cancel, language: lang)) {
            persistEmail()
            dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button {
            Task { await send() }
          } label: {
            if isSending {
              ProgressView()
            } else {
              Text(L10n.t(.feedbackSendButton, language: lang)).fontWeight(.bold)
            }
          }
          .disabled(!emailValid || !hasContent || loadingImages || isSending)
        }
      }
      .onAppear { email = model.settings.feedbackEmail ?? "" }
      .onChange(of: pickerItems) { _, items in
        guard !items.isEmpty else { return }
        Task { await loadImages(items) }
      }
    }
  }

  private func persistEmail() {
    let e = VibeFeedbackPresenter.normalizeEmail(email)
    guard e.isEmpty || FeedbackSupport.isValidEmail(e) else { return }
    model.updateSettings { $0.feedbackEmail = e.isEmpty ? nil : e }
  }

  private func loadImages(_ items: [PhotosPickerItem]) async {
    loadingImages = true
    defer {
      loadingImages = false
      pickerItems = []
    }
    for item in items {
      guard images.count < 6 else { break }
      guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
      let processed: (Data, UIImage)? = await Task.detached(priority: .userInitiated) {
        guard let ui = UIImage(data: data) else { return nil }
        let jpeg = ui.jpegData(compressionQuality: 0.82) ?? data
        let thumb = ui.preparingThumbnail(of: CGSize(width: 160, height: 160)) ?? ui
        return (jpeg, thumb)
      }.value
      if let p = processed {
        images.append(FeedbackImage(jpeg: p.0, thumbnail: p.1))
      }
    }
  }

  private func send() async {
    let lang = model.resolvedLanguage
    let cleanEmail = VibeFeedbackPresenter.normalizeEmail(email)
    guard FeedbackSupport.isValidEmail(cleanEmail) else {
      statusIsError = true
      statusBanner = L10n.t(.feedbackEmailInvalid, language: lang)
      return
    }
    persistEmail()
    isSending = true
    defer { isSending = false }

    let payload = await FeedbackSupport.buildPayload(
      recipient: cleanEmail,
      summary: summary,
      details: details,
      diagnosticsText: includeDiagnostics ? model.diagnosticsText() : nil,
      imageJPEGs: images.map(\.jpeg),
      includeRecentLogs: includeRecentLogs
    )

    if !VibeFeedbackPresenter.shared.canSendMail && !payload.attachments.isEmpty {
      statusIsError = false
      statusBanner = L10n.t(.feedbackGmailShareHint, language: lang)
    }

    let result = await VibeFeedbackPresenter.shared.present(payload)
    switch result {
    case .mailSent:
      model.banner = L10n.t(.feedbackSentBanner, language: lang)
      dismiss()
    case .mailSavedDraft:
      statusIsError = false
      statusBanner = L10n.t(.feedbackSavedDraftBanner, language: lang)
      model.banner = L10n.t(.feedbackSavedDraftBanner, language: lang)
    case .mailCancelled:
      break
    case .mailFailed:
      statusIsError = true
      statusBanner = L10n.t(.feedbackSendFailedBanner, language: lang)
    case .sharedViaActivitySheet:
      statusIsError = false
      statusBanner = L10n.t(.feedbackGmailShareHint, language: lang)
    case .openedGmailCompose, .openedMailto:
      dismiss()
    case .noEmailAppAvailable:
      statusIsError = true
      statusBanner = L10n.t(.feedbackNoMailApp, language: lang)
    case .invalidRecipient:
      statusIsError = true
      statusBanner = L10n.t(.feedbackEmailInvalid, language: lang)
    }
  }
}

// MARK: - Metadata editor

enum MetadataEditorSupport {
  static var backingSuffix: String { L10n.t(.metadataBackingSuffix) }
  private static let suffixRegex = try! NSRegularExpression(
    pattern:
      #"[\(（\[【]\s*(伴奏|纯伴奏|backing(\s*track)?|instrumental|inst\.?|off\s*vocal|karaoke)\s*[\)）\]】]"#,
    options: [.caseInsensitive])

  static func looksLikeBacking(_ t: Track) -> Bool {
    if SmartFilenameParser.parse(t.location.fileName).isBackingTrack { return true }
    for s in [t.location.fileName, t.title ?? "", t.override?.title ?? ""] {
      let lower = s.lowercased()
      if lower.contains("伴奏") || lower.contains("backing") || lower.contains("inst")
        || lower.contains("karaoke") || lower.contains("off vocal")
      {
        return true
      }
    }
    return false
  }

  static func hasBackingSuffix(_ s: String) -> Bool {
    suffixRegex.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
      != nil
  }

  static func applyingBackingSuffix(_ title: String) -> String {
    let t = title.trimmingCharacters(in: .whitespaces)
    return hasBackingSuffix(t) ? t : t + backingSuffix
  }
}

struct MetadataEditorView: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.dismiss) private var dismiss
  let tracks: [Track]
  private let isBatch: Bool

  @State private var title = ""
  @State private var artist = ""
  @State private var album = ""
  @State private var albumArtist = ""
  @State private var year = ""
  @State private var genre = ""
  @State private var trackNo = ""
  @State private var bpm = ""
  @State private var searchTitle = ""
  @State private var searchArtist = ""
  @State private var candidates: [MetadataCandidate] = []
  @State private var searching = false
  @State private var searched = false
  @State private var stagedCandidateID: String?
  @State private var stagedCoverURL: String?
  @State private var coverItem: PhotosPickerItem?
  @State private var pickedCoverData: Data?
  @State private var pickedCoverImage: UIImage?
  @State private var keepBackingSuffix = false
  @State private var saving = false
  @State private var showDetails = false
  @State private var populated = false
  @State private var mixed: Set<String> = []

  init(track: Track) {
    tracks = [track]
    isBatch = false
  }

  init(tracks: [Track]) {
    self.tracks = tracks
    isBatch = tracks.count > 1
  }

  private var track: Track { tracks[0] }

  var body: some View {
    let lang = model.resolvedLanguage
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)
        Form {
          coverSection
          if !isBatch { onlineSection }
          tagsSection
          if !isBatch && track.override != nil {
            Section {
              Button(L10n.t(.metadataRestoreDefault, language: lang), role: .destructive) {
                model.saveOverride(nil, for: track)
                model.banner = L10n.f(
                  .metadataRestoredBanner, language: lang, track.location.fileName)
                dismiss()
              }
            }
          }
          if !isBatch { fileSection }
        }
        .scrollContentBackground(.hidden)
      }
      .navigationTitle(
        isBatch
          ? L10n.f(.metadataBatchTitle, language: lang, tracks.count)
          : L10n.t(.metadataSingleTitle, language: lang)
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.t(.cancel, language: lang)) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          if saving {
            ProgressView()
          } else {
            Button(L10n.t(.save, language: lang)) { Task { await save() } }.fontWeight(.bold)
          }
        }
      }
      .onAppear(perform: populate)
      .onChange(of: coverItem) { _, item in
        guard let item else { return }
        Task { await loadCover(item) }
      }
      .sheet(isPresented: $showDetails) {
        FileDetailsSheet(track: track)
          .environment(\.appLanguage, lang)
          .environmentObject(model)
      }
      .interactiveDismissDisabled(saving)
    }
  }

  private var coverSection: some View {
    let lang = model.resolvedLanguage
    return Section {
      HStack(spacing: 14) {
        coverPreview
          .frame(width: 88, height: 88)
          .clipShape(.rect(cornerRadius: 16, style: .continuous))
        VStack(alignment: .leading, spacing: 8) {
          PhotosPicker(selection: $coverItem, matching: .images) {
            Label(L10n.t(.metadataChooseCover, language: lang), systemImage: "photo.on.rectangle")
          }
          .buttonStyle(.bordered)
          .tint(LuminousPalette.coral)
          if pickedCoverData != nil || stagedCoverURL != nil {
            Button(L10n.t(.metadataRevertCover, language: lang)) {
              pickedCoverData = nil
              pickedCoverImage = nil
              stagedCoverURL = nil
              coverItem = nil
            }
            .font(.footnote)
          }
          if isBatch {
            Text(L10n.f(.metadataBatchCoverHint, language: lang, tracks.count))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      .padding(.vertical, 4)
    }
  }

  @ViewBuilder private var coverPreview: some View {
    if let img = pickedCoverImage {
      Image(uiImage: img).resizable().scaledToFill()
    } else if let staged = stagedCoverURL, let url = URL(string: staged) {
      AsyncImage(url: url) { phase in
        if let image = phase.image {
          image.resizable().scaledToFill()
        } else {
          ZStack {
            Color(.tertiarySystemFill)
            ProgressView()
          }
        }
      }
    } else {
      ArtworkView(
        url: model.artworkURL(for: track), size: 88,
        symbol: track.kind == .video ? "film" : "music.note", seed: track.displayTitle)
    }
  }

  private var onlineSection: some View {
    let lang = model.resolvedLanguage
    return Section {
      TextField(L10n.t(.metadataFieldTitle, language: lang), text: $searchTitle)
      TextField(L10n.t(.metadataFieldArtist, language: lang), text: $searchArtist)
      Button {
        Task { await search() }
      } label: {
        HStack {
          Label(
            L10n.t(
              searching ? .metadataOnlineSearching : .metadataOnlineMatchButton, language: lang),
            systemImage: "sparkles"
          )
          .foregroundStyle(LuminousPalette.coral)
          Spacer()
          if searching { ProgressView() }
        }
      }
      .disabled(searching || searchTitle.nonBlank == nil)
      Toggle(L10n.t(.metadataKeepBackingToggle, language: lang), isOn: $keepBackingSuffix)
        .tint(LuminousPalette.coral)
        .onChange(of: keepBackingSuffix) { _, on in
          if on, stagedCandidateID != nil, let t = title.nonBlank {
            title = MetadataEditorSupport.applyingBackingSuffix(t)
          }
        }
      if !candidates.isEmpty {
        Text(L10n.f(.metadataMatchesFound, language: lang, candidates.count))
          .font(.caption).foregroundStyle(.secondary)
      }
      ForEach(candidates) { c in
        Button {
          stage(c)
        } label: {
          CandidateRow(candidate: c, isStaged: stagedCandidateID == c.id)
        }
        .buttonStyle(.plain)
        .listRowBackground(stagedCandidateID == c.id ? LuminousPalette.coral.opacity(0.12) : nil)
      }
      if searched && candidates.isEmpty && !searching {
        Text(L10n.t(.metadataNoMatches, language: lang)).font(.footnote).foregroundStyle(.secondary)
      }
    } header: {
      Text(L10n.t(.metadataOnlineHeader, language: lang))
    } footer: {
      Text(L10n.t(.metadataOnlineFooter, language: lang))
    }
  }

  private var tagsSection: some View {
    let lang = model.resolvedLanguage
    return Section {
      field(
        L10n.t(isBatch ? .metadataLockedTitle : .metadataFieldTitle, language: lang),
        $title, key: "title", locked: isBatch)
      field(L10n.t(.metadataFieldArtist, language: lang), $artist, key: "artist")
      field(L10n.t(.metadataFieldAlbum, language: lang), $album, key: "album")
      field(L10n.t(.metadataFieldAlbumArtist, language: lang), $albumArtist, key: "albumArtist")
      field(L10n.t(.metadataFieldYear, language: lang), $year, key: "year")
        .keyboardType(.numberPad)
      field(L10n.t(.metadataFieldGenre, language: lang), $genre, key: "genre")
      field(
        L10n.t(isBatch ? .metadataLockedTrackNumber : .metadataFieldTrackNumber, language: lang),
        $trackNo, key: "trackNo", locked: isBatch
      )
      .keyboardType(.numberPad)
      if !isBatch {
        field("BPM", $bpm, key: "bpm").keyboardType(.decimalPad)
      }
    } header: {
      Text(L10n.t(.metadataTagsHeader, language: lang))
    } footer: {
      if isBatch {
        Text(L10n.t(.metadataBatchFooter, language: lang))
      }
    }
  }

  private var fileSection: some View {
    let lang = model.resolvedLanguage
    return Section(L10n.t(.metadataFileHeader, language: lang)) {
      LabeledContent(L10n.t(.metadataFileName, language: lang), value: track.location.fileName)
      LabeledContent(
        L10n.t(.metadataFolder, language: lang),
        value: track.location.folderPath.isEmpty ? "/" : track.location.folderPath)
      LabeledContent(
        L10n.t(.metadataDuration, language: lang),
        value: PracticeMath.formatDuration(track.durationMs))
      LabeledContent(
        L10n.t(.metadataSize, language: lang), value: AppModel.formatByteSize(track.fileSize))
      Button {
        showDetails = true
      } label: {
        Label(L10n.t(.metadataFileDetailsButton, language: lang), systemImage: "info.circle")
      }
    }
  }

  private func field(
    _ label: String, _ text: Binding<String>, key: String, locked: Bool = false
  ) -> some View {
    let lang = model.resolvedLanguage
    return VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      TextField(
        locked
          ? L10n.t(.metadataPlaceholderLocked, language: lang)
          : (mixed.contains(key) ? L10n.t(.metadataPlaceholderMixed, language: lang) : ""),
        text: text
      )
      .disabled(locked)
      .foregroundStyle(locked ? Color.secondary : Color.primary)
    }
  }

  private func populate() {
    guard !populated else { return }
    populated = true
    if isBatch {
      func common(_ key: String, _ f: (Track) -> String?) -> String {
        let values = Set(tracks.map { f($0)?.nonBlank ?? "" })
        if values.count == 1 { return values.first ?? "" }
        mixed.insert(key)
        return ""
      }
      artist = common("artist") { $0.override?.artist ?? $0.artist }
      album = common("album") { $0.override?.album ?? $0.album }
      albumArtist = common("albumArtist") { $0.override?.albumArtist ?? $0.albumArtist }
      year = common("year") { ($0.override?.year ?? $0.year).map(String.init) }
      genre = common("genre") { $0.override?.genre ?? $0.genre }
      return
    }
    let o = track.override
    title = o?.title ?? track.title ?? ""
    artist = o?.artist ?? track.artist ?? ""
    album = o?.album ?? track.album ?? ""
    albumArtist = o?.albumArtist ?? track.albumArtist ?? ""
    year = (o?.year ?? track.year).map(String.init) ?? ""
    genre = o?.genre ?? track.genre ?? ""
    trackNo = (o?.trackNumber ?? track.trackNumber).map(String.init) ?? ""
    bpm = track.bpm.map { String(format: "%.1f", $0) } ?? ""
    let q = MetadataQuery.from(track)
    searchTitle = q.title
    searchArtist = q.artist ?? ""
    keepBackingSuffix = MetadataEditorSupport.looksLikeBacking(track)
  }

  private func stage(_ c: MetadataCandidate) {
    stagedCandidateID = c.id
    let t = c.title.trimmingCharacters(in: .whitespaces)
    title = keepBackingSuffix ? MetadataEditorSupport.applyingBackingSuffix(t) : t
    artist = c.artist
    album = c.album ?? ""
    albumArtist = c.artist
    if let y = c.year, y > 0 { year = String(y) }
    if let g = c.genre?.nonBlank { genre = g }
    if let n = c.trackNumber, n > 0 { trackNo = String(n) }
    if let cover = c.coverURL?.nonBlank {
      stagedCoverURL = cover
      pickedCoverData = nil
      pickedCoverImage = nil
    } else if pickedCoverData == nil {
      stagedCoverURL = nil
    }
  }

  private func loadCover(_ item: PhotosPickerItem) async {
    let lang = model.resolvedLanguage
    guard let data = try? await item.loadTransferable(type: Data.self) else {
      model.banner = L10n.t(.metadataImageReadError, language: lang)
      return
    }
    let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
      UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 400, height: 400))
    }.value
    guard let decoded else {
      model.banner = L10n.t(.metadataImageInvalidError, language: lang)
      return
    }
    pickedCoverData = data
    pickedCoverImage = decoded
    stagedCoverURL = nil
  }

  private func search() async {
    searching = true
    let q = MetadataQuery(
      title: searchTitle, artist: searchArtist.nonBlank, album: nil,
      durationMs: track.durationMs > 0 ? track.durationMs : nil)
    candidates = await model.searchCandidates(for: track, query: q)
    searching = false
    searched = true
  }

  private func save() async {
    saving = true
    defer { saving = false }
    if isBatch {
      let patch = TagOverride(
        title: nil, artist: artist.nonBlank, album: album.nonBlank,
        albumArtist: albumArtist.nonBlank, year: Int(year).flatMap { $0 > 0 ? $0 : nil },
        genre: genre.nonBlank, trackNumber: nil, coverURL: nil)
      model.applyBatchEdit(patch, to: tracks)
      if let data = pickedCoverData {
        model.saveCustomCover(data, for: tracks)
      } else if let cover = stagedCoverURL {
        await model.downloadCover(cover, for: tracks)
      }
      dismiss()
      return
    }

    func diff(_ v: String, _ embedded: String?) -> String? {
      guard let n = v.nonBlank else { return nil }
      return n == embedded?.nonBlank ? nil : n
    }
    func diffInt(_ v: String, _ embedded: Int?) -> Int? {
      guard let n = Int(v.trimmingCharacters(in: .whitespaces)), n > 0 else { return nil }
      return n == embedded ? nil : n
    }
    let o = TagOverride(
      title: diff(title, track.title), artist: diff(artist, track.artist),
      album: diff(album, track.album), albumArtist: diff(albumArtist, track.albumArtist),
      year: diffInt(year, track.year), genre: diff(genre, track.genre),
      trackNumber: diffInt(trackNo, track.trackNumber),
      coverURL: stagedCoverURL ?? track.override?.coverURL)
    model.saveOverride(o.isEmpty ? nil : o, for: track)

    let newBPM = Double(bpm.replacingOccurrences(of: ",", with: ".")).flatMap {
      $0 > 0 && $0.isFinite ? $0 : nil
    }
    let oldRounded = track.bpm.map { ($0 * 10).rounded() / 10 }
    if newBPM.map({ ($0 * 10).rounded() / 10 }) != oldRounded {
      model.setBPM(track, bpm: newBPM, source: .manual)
    }

    let lang = model.resolvedLanguage
    if let data = pickedCoverData {
      model.saveCustomCover(data, for: [track])
    } else if let cover = stagedCoverURL {
      if !(await model.downloadCover(cover, for: [track])) {
        model.banner = L10n.t(.metadataSavedCoverFailedBanner, language: lang)
        dismiss()
        return
      }
    }
    model.banner = L10n.f(
      .metadataSavedBanner, language: lang, title.nonBlank ?? track.displayTitle)
    dismiss()
  }
}

struct CandidateRow: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let candidate: MetadataCandidate
  var isStaged: Bool = false

  var body: some View {
    HStack(spacing: 12) {
      AsyncImage(url: candidate.coverURL.flatMap(URL.init(string:))) { phase in
        if let image = phase.image {
          image.resizable().scaledToFill()
        } else {
          Image(systemName: "photo").foregroundStyle(.secondary)
        }
      }
      .frame(width: 52, height: 52)
      .background(Color(.tertiarySystemFill))
      .clipShape(.rect(cornerRadius: 10, style: .continuous))
      VStack(alignment: .leading, spacing: 2) {
        Text(candidate.title).font(.body.weight(.semibold)).lineLimit(1)
        Text(
          "\(candidate.artist) · \(candidate.album ?? L10n.t(.metadataCandidateSingle, language: lang))"
        )
          .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        HStack(spacing: 6) {
          Text(candidate.source == .musicBrainz ? "MB" : "iTunes")
            .foregroundStyle(LuminousPalette.accentText(scheme))
          Text("\(Int((candidate.score * 100).rounded()))%").monospacedDigit()
          if let y = candidate.year { Text(String(y)) }
        }
        .font(.caption)
        if isStaged {
          Text(L10n.t(.metadataCandidateStaged, language: lang))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(LuminousPalette.accentText(scheme))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(LuminousPalette.coral.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
        }
      }
      Spacer(minLength: 0)
      if isStaged {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(LuminousPalette.coral)
      }
    }
    .contentShape(Rectangle())
  }
}

// MARK: - File details

struct MediaFileInfo: Sendable {
  var container: String
  var codec: String?
  var sampleRate: Double?
  var bitDepth: Int?
  var bitrateKbps: Int?
  var channels: Int?
  var durationMs: Int64?

  static func read(url: URL, fileSize: Int64, fallbackDurationMs: Int64) -> MediaFileInfo {
    var info = MediaFileInfo(container: url.pathExtension.uppercased())
    let size =
      fileSize > 0
      ? fileSize
      : Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    if let f = try? PlayableAudioSource.openAudioFile(url) {
      let asbd = f.fileFormat.streamDescription.pointee
      info.codec = codecName(asbd.mFormatID)
      info.sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : f.fileFormat.sampleRate
      info.channels = Int(f.fileFormat.channelCount)
      if asbd.mBitsPerChannel > 0 {
        info.bitDepth = Int(asbd.mBitsPerChannel)
      } else if asbd.mFormatID == kAudioFormatAppleLossless || asbd.mFormatID == kAudioFormatFLAC {
        switch asbd.mFormatFlags {
        case 1: info.bitDepth = 16
        case 2: info.bitDepth = 20
        case 3: info.bitDepth = 24
        case 4: info.bitDepth = 32
        default: break
        }
      }
      let sr = f.fileFormat.sampleRate
      if sr > 0, f.length > 0 { info.durationMs = Int64(Double(f.length) / sr * 1000) }
    }
    if info.durationMs == nil, fallbackDurationMs > 0 { info.durationMs = fallbackDurationMs }
    let isPCM = info.codec == "PCM"
    if !isPCM || info.bitDepth == nil, let d = info.durationMs, d > 0, size > 0 {
      info.bitrateKbps = Int((Double(size) * 8 / (Double(d) / 1000) / 1000).rounded())
    }
    return info
  }

  static func codecName(_ id: AudioFormatID) -> String {
    switch id {
    case kAudioFormatLinearPCM: return "PCM"
    case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
      kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
      return "AAC"
    case kAudioFormatMPEGLayer3: return "MP3"
    case kAudioFormatAppleLossless: return "ALAC"
    case kAudioFormatFLAC: return "FLAC"
    case kAudioFormatOpus: return "Opus"
    case kAudioFormatAC3: return "AC-3"
    case kAudioFormatEnhancedAC3: return "E-AC-3"
    case kAudioFormatAppleIMA4: return "IMA4"
    case kAudioFormatULaw: return "µ-law"
    case kAudioFormatALaw: return "A-law"
    default:
      let bytes = [24, 16, 8, 0].map { UInt8((id >> $0) & 0xFF) }
      let s = String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces)
      return s?.isEmpty == false ? s! : L10n.t(.unknown)
    }
  }
}

struct FileDetailsSheet: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  let track: Track
  @State private var info: MediaFileInfo?
  @State private var loading = true

  var body: some View {
    let lang = model.resolvedLanguage
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            detailCard(L10n.t(.fileDetailsSectionFile, language: lang)) {
              row(L10n.t(.metadataFileName, language: lang), track.location.fileName)
              row(L10n.t(.fileDetailsRelativePath, language: lang), track.location.relativePath)
              row(
                L10n.t(.fileDetailsFileSize, language: lang),
                AppModel.formatByteSize(track.fileSize))
              row(
                L10n.t(.fileDetailsModifiedAt, language: lang),
                track.modifiedAt.formatted(date: .abbreviated, time: .shortened))
            }

            detailCard(
              L10n.t(
                track.kind == .video ? .fileDetailsSectionMedia : .fileDetailsSectionAudio,
                language: lang)
            ) {
              if loading {
                HStack(spacing: 8) {
                  ProgressView().tint(LuminousPalette.coral)
                  Text(L10n.t(.fileDetailsLoading, language: lang))
                    .font(.footnote).foregroundStyle(LuminousPalette.inkMuted(scheme))
                }
                .padding(.vertical, 6)
              } else {
                let i = info
                row(
                  L10n.t(.fileDetailsFormat, language: lang),
                  [i?.container, i?.codec].compactMap { $0?.nonBlank }.joined(separator: " · "))
                if let sr = i?.sampleRate {
                  row(
                    L10n.t(.fileDetailsSampleRate, language: lang),
                    sr.truncatingRemainder(dividingBy: 1000) == 0
                      ? "\(Int(sr / 1000)) kHz" : String(format: "%.1f kHz", sr / 1000))
                }
                if let bd = i?.bitDepth {
                  row(L10n.t(.fileDetailsBitDepth, language: lang), "\(bd) bit")
                }
                if let br = i?.bitrateKbps {
                  row(L10n.t(.fileDetailsBitrate, language: lang), "\(br) kbps")
                }
                if let ch = i?.channels {
                  row(L10n.t(.fileDetailsChannels, language: lang), channelLabel(ch, lang: lang))
                }
                row(
                  L10n.t(.metadataDuration, language: lang),
                  PracticeMath.formatDuration(i?.durationMs ?? track.durationMs))
                if track.kind == .video, track.videoWidth > 0 {
                  row(
                    L10n.t(.fileDetailsResolution, language: lang),
                    "\(track.videoWidth) × \(track.videoHeight)")
                }
              }
            }

            detailCard(L10n.t(.fileDetailsSectionPractice, language: lang)) {
              row(
                "BPM",
                track.bpm.map { String(format: "%.1f", $0) }
                  ?? L10n.t(.fileDetailsBpmUnset, language: lang))
            }
          }
          .padding(16)
        }
        .scrollIndicators(.hidden)
      }
      .navigationTitle(L10n.t(.fileDetailsTitle, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.t(.done, language: lang)) { dismiss() }
        }
      }
      .task { await load() }
    }
  }

  private func detailCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.caption.weight(.bold))
        .foregroundStyle(LuminousPalette.inkMuted(scheme))
        .padding(.horizontal, 6)
      VStack(alignment: .leading, spacing: 10) {
        content()
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .luminousCard(cornerRadius: 18)
    }
  }

  private func row(_ label: String, _ value: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Text(label)
        .font(.footnote.weight(.medium))
        .foregroundStyle(LuminousPalette.inkMuted(scheme))
      Spacer()
      Text(value.isEmpty ? "—" : value)
        .font(.footnote.monospacedDigit())
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        .textSelection(.enabled)
        .multilineTextAlignment(.trailing)
    }
  }

  private func channelLabel(_ ch: Int, lang: ResolvedLanguage) -> String {
    switch ch {
    case 1: return L10n.t(.fileDetailsMono, language: lang)
    case 2: return L10n.t(.fileDetailsStereo, language: lang)
    default: return L10n.f(.fileDetailsChannelsCount, language: lang, ch)
    }
  }

  private func load() async {
    let scanner = model.scanner
    let t = track
    info = await Task.detached(priority: .userInitiated) { () -> MediaFileInfo? in
      scanner.withFileAccess(t) { url in
        MediaFileInfo.read(url: url, fileSize: t.fileSize, fallbackDurationMs: t.durationMs)
      }
    }.value
    loading = false
  }
}

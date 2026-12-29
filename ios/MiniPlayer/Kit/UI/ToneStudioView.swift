// Guitar Tone Studio Tab (Concept C Luminous Glass):
//   - LuminousTopBar with USB Audio Interface / Latency badge, Chromatic Tuner toggle, and Live
//   Monitor pill
//   - Feedback safety warning banner & collapsible precision Chromatic Tuner bar
//   - Tappable preset name picker pill + localized preset notes + IN/OUT real-time meters
//   - Interactive 6-block signal chain (Gate -> Drive [Dual-Mode] -> NAM -> IR Cab -> EQ -> Space)
//   - Focused block inspector card with LuminousGradientSliders and asset pickers
//   - Hands-free DI Audition Looper (built-in J-Rock / Blues / Clean riffs + 15s live DI recorder)

import SwiftUI
import UIKit

enum ToneSignalBlock: String, CaseIterable, Identifiable {
  case gate
  case drive
  case nam
  case cab
  case eq
  case space

  var id: String { rawValue }
}

private struct AssetSheetRequest: Identifiable {
  let id = UUID()
  let slot: ToneAssetKind
}

private struct Tone3000SheetRequest: Identifiable {
  let id = UUID()
  let slot: ToneAssetKind?
}

struct ToneStudioView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var guitar: GuitarRigController
  @EnvironmentObject var modals: LuminousModalPresenter
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  @State private var selectedBlock: ToneSignalBlock = .nam
  @State private var showPresetPicker = false
  @State private var showIOSheet = false
  @State private var assetPickerRequest: AssetSheetRequest?
  @State private var pendingTone3000Slot: ToneAssetKind?
  @State private var tone3000Request: Tone3000SheetRequest?
  @State private var fileImportRequest: AssetSheetRequest?
  @State private var showInterchangeImporter = false
  @State private var shareFileItem: ShareFileItem?

  var body: some View {
    VStack(spacing: 0) {
      topBar

      ScrollView {
        VStack(spacing: 12) {
          if guitar.feedbackSafetyBlocked {
            feedbackGuardCard
              .transition(.opacity.combined(with: .move(edge: .top)))
          }

          if guitar.tunerVisible {
            ToneChromaticTunerCard(telemetry: guitar.telemetry, guitar: guitar)
              .transition(.opacity.combined(with: .move(edge: .top)))
          }

          presetAndMetersCard
          signalChainStrip
          focusedInspectorCard
          diAuditionCard
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        // Clear floating MiniPlayerBar + 3-tab LuminousTabDock
        .padding(.bottom, 148)
      }
      .scrollIndicators(.hidden)
      .animation(.spring(response: 0.28, dampingFraction: 0.85), value: guitar.tunerVisible)
      .animation(
        .spring(response: 0.28, dampingFraction: 0.85), value: guitar.feedbackSafetyBlocked)
    }
    .sheet(isPresented: $showPresetPicker) {
      TonePresetPickerSheet(initialIsCustom: !guitar.editingPreset.isBuiltIn)
        .environmentObject(model)
        .environmentObject(guitar)
        .environment(\.appLanguage, lang)
    }
    .sheet(isPresented: $showIOSheet) {
      ToneIOConfigSheet()
        .environmentObject(guitar)
        .environment(\.appLanguage, lang)
    }
    .sheet(
      item: $assetPickerRequest,
      onDismiss: {
        if let slot = pendingTone3000Slot {
          pendingTone3000Slot = nil
          tone3000Request = Tone3000SheetRequest(slot: slot)
        }
      }
    ) { req in
      ToneAssetPickerSheet(slot: req.slot) {
        pendingTone3000Slot = req.slot
      }
      .environmentObject(guitar)
      .environment(\.appLanguage, lang)
    }
    .sheet(item: $tone3000Request) { req in
      Tone3000BrowserSheet(preferredSlot: req.slot)
        .environmentObject(model)
        .environmentObject(guitar)
        .environment(\.appLanguage, lang)
    }
    .sheet(item: $fileImportRequest) { req in
      ToneDocumentPicker(targetSlot: req.slot) { url in
        guitar.importLocalFile(url: url, targetSlot: req.slot)
      }
    }
    .sheet(isPresented: $showInterchangeImporter) {
      PlayToneInterchangePicker { url in
        Task {
          if let res = await guitar.importInterchangeFile(
            url: url, tracks: model.tracks, targetTrackID: nil, forceTargetTrack: false,
            language: lang)
          {
            model.banner = res.banner
          }
        }
      }
    }
    .sheet(item: $shareFileItem) { item in
      ActivityShareSheet(items: [item.url])
    }
  }

  // MARK: - Top Bar

  private var topBar: some View {
    LuminousTopBar(title: L10n.t(.toneHeaderTitle, language: lang)) {
      HStack(spacing: 7) {
        // USB Interface / Latency pill
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          showIOSheet = true
        } label: {
          HStack(spacing: 5) {
            Circle()
              .fill(routeStatusColor)
              .frame(width: 7, height: 7)
            Text(routeShortLabel)
              .font(.system(size: 11, weight: .bold, design: .monospaced))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .lineLimit(1)
          }
          .padding(.horizontal, 9)
          .frame(height: 34)
          .background {
            ZStack {
              Capsule().fill(.ultraThinMaterial)
              Capsule().fill(LuminousPalette.glassFill(scheme, strong: true))
            }
          }
          .overlay {
            Capsule().strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 1)
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t(.toneIoSheetTitle, language: lang))

        // Tuner toggle button
        LuminousGlassIconButton(
          systemImage: "tuningfork",
          size: 34,
          iconSize: 14,
          tint: guitar.tunerVisible ? LuminousPalette.accentText(scheme) : nil,
          accessibilityLabel: L10n.t(.toneTunerTitle, language: lang)
        ) {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          guitar.toggleTuner()
        }

        // Live monitor toggle pill
        Button {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          guitar.toggleLiveMonitor()
        } label: {
          HStack(spacing: 5) {
            Circle()
              .fill(guitar.liveMonitorEnabled ? Color.white : LuminousPalette.inkMuted(scheme))
              .frame(width: 6.5, height: 6.5)
            Text(
              L10n.t(
                guitar.liveMonitorEnabled ? .toneLiveOn : .toneLiveOff, language: lang)
            )
            .font(.system(size: 11, weight: .bold))
            .lineLimit(1)
          }
          .foregroundStyle(
            guitar.liveMonitorEnabled ? Color.white : LuminousPalette.inkPrimary(scheme)
          )
          .padding(.horizontal, 11)
          .frame(height: 34)
          .background {
            if guitar.liveMonitorEnabled {
              Capsule().fill(
                LinearGradient(
                  colors: [
                    LuminousPalette.emerald,
                    Color(red: 0.02, green: 0.59, blue: 0.41),
                  ],
                  startPoint: .topLeading,
                  endPoint: .bottomTrailing))
            } else {
              ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(LuminousPalette.glassFill(scheme, strong: true))
              }
            }
          }
          .overlay {
            Capsule().strokeBorder(
              guitar.liveMonitorEnabled
                ? Color.white.opacity(0.32) : LuminousPalette.glassBorder(scheme),
              lineWidth: 1)
          }
          .shadow(
            color: guitar.liveMonitorEnabled ? LuminousPalette.emerald.opacity(0.38) : .clear,
            radius: 10, y: 3)
        }
        .buttonStyle(.plain)
      }
    }
  }

  private var routeStatusColor: Color {
    if guitar.routeSummary.isUSBInterface { return LuminousPalette.emerald }
    if guitar.routeSummary.isWiredSafeOutput { return LuminousPalette.coral }
    return LuminousPalette.inkMuted(scheme)
  }

  private var routeShortLabel: String {
    let r = guitar.routeSummary
    if r.isUSBInterface {
      let shortName: String = {
        let lower = (r.inputName + " " + r.outputName).lowercased()
        if lower.contains("id14") { return "iD14" }
        if lower.contains("ai-1") || lower.contains("rode") || lower.contains("røde") {
          return "AI-1"
        }
        if lower.contains("scarlett") { return "Scarlett" }
        return "USB"
      }()
      if r.roundTripLatencyMs > 0.1 {
        return String(format: "%@ · %.1fms", shortName, r.roundTripLatencyMs)
      }
      return shortName
    }
    if r.isWiredSafeOutput {
      return r.roundTripLatencyMs > 0.1
        ? String(format: "%.1fms", r.roundTripLatencyMs)
        : L10n.t(.toneRouteWiredShort, language: lang)
    }
    return L10n.t(.toneNoInterfaceShort, language: lang)
  }

  // MARK: - Feedback Safety Warning

  private var feedbackGuardCard: some View {
    HStack(spacing: 10) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(LuminousPalette.crimson)

      VStack(alignment: .leading, spacing: 2) {
        Text(L10n.t(.toneFeedbackGuardTitle, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.crimson)
        Text(L10n.t(.toneFeedbackGuardMessage, language: lang))
          .font(.caption2)
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 4)
      Button {
        showIOSheet = true
      } label: {
        Text("I/O")
          .font(.caption2.weight(.bold))
          .foregroundStyle(LuminousPalette.accentText(scheme))
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .background(Capsule().fill(LuminousPalette.coral.opacity(0.16)))
      }
      .buttonStyle(.plain)
    }
    .padding(12)
    .background {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(LuminousPalette.crimson.opacity(scheme == .dark ? 0.16 : 0.10))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(LuminousPalette.crimson.opacity(0.40), lineWidth: 1)
    }
  }

  // MARK: - Preset Strip + Description + Dual Level Meters

  private var presetAndMetersCard: some View {
    let isBuiltIn = guitar.editingPreset.isBuiltIn
    return VStack(alignment: .leading, spacing: 10) {
      // Row 1: Tappable Preset Name Picker Pill + More menu
      HStack(spacing: 7) {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          showPresetPicker = true
        } label: {
          HStack(spacing: 6) {
            Circle()
              .fill(
                isBuiltIn
                  ? categoryColor(guitar.editingPreset.category) : LuminousPalette.violet
              )
              .frame(width: 6.5, height: 6.5)

            Text(guitar.editingPreset.name)
              .font(.subheadline.weight(.bold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .lineLimit(1)

            Text(
              L10n.t(
                isBuiltIn ? .tonePresetBuiltInBadge : .tonePresetCustomBadge,
                language: lang)
            )
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(
              isBuiltIn ? LuminousPalette.inkSecondary(scheme) : LuminousPalette.violet
            )
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background {
              Capsule().fill(
                isBuiltIn
                  ? LuminousPalette.glassBorder(scheme).opacity(0.65)
                  : LuminousPalette.violet.opacity(scheme == .dark ? 0.22 : 0.14))
            }

            if guitar.hasUnsavedChanges {
              Circle()
                .fill(LuminousPalette.coral)
                .frame(width: 6.5, height: 6.5)
            }

            Spacer(minLength: 2)

            Image(systemName: "chevron.down")
              .font(.system(size: 10.5, weight: .bold))
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
          .padding(.horizontal, 10)
          .frame(height: 32)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background {
            Capsule().fill(LuminousPalette.pillMuted(scheme))
          }
          .overlay {
            Capsule().strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 0.75)
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t(.tonePresetPickerTitle, language: lang))

        Button {
          presentPresetActionSheet()
        } label: {
          Image(systemName: "ellipsis")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            .frame(width: 30, height: 30)
            .background(Circle().fill(LuminousPalette.pillMuted(scheme)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t(.more, language: lang))
      }

      // Row 2: Unsaved/Read-Only status + 1-tap Revert & Save / Save As buttons
      HStack(spacing: 7) {
        Text(
          L10n.t(
            isBuiltIn
              ? (guitar.hasUnsavedChanges
                ? .tonePresetBuiltInUnsaved : .tonePresetBuiltInReadOnlyHint)
              : (guitar.hasUnsavedChanges ? .tonePresetUnsaved : .tonePresetSavedHint),
            language: lang)
        )
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(
          guitar.hasUnsavedChanges
            ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme)
        )
        .lineLimit(1)

        Spacer(minLength: 4)

        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          if guitar.revertUnsavedChanges() {
            model.banner = L10n.f(
              .tonePresetRevertedBanner, language: lang, guitar.editingPreset.name)
          }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "arrow.uturn.backward")
              .font(.system(size: 10, weight: .bold))
            Text(L10n.t(.tonePresetRevertShort, language: lang))
              .font(.caption.weight(.bold))
          }
          .foregroundStyle(
            guitar.hasUnsavedChanges
              ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme)
          )
          .padding(.horizontal, 10)
          .frame(height: 28)
          .background {
            Capsule().fill(
              guitar.hasUnsavedChanges
                ? LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)
                : LuminousPalette.pillMuted(scheme))
          }
          .overlay {
            Capsule().strokeBorder(
              guitar.hasUnsavedChanges
                ? LuminousPalette.coral.opacity(0.38) : Color.clear,
              lineWidth: 0.75)
          }
        }
        .buttonStyle(.plain)
        .disabled(!guitar.hasUnsavedChanges)
        .opacity(guitar.hasUnsavedChanges ? 1 : 0.45)
        .accessibilityLabel(L10n.t(.tonePresetRevert, language: lang))

        if isBuiltIn {
          Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            presentSaveAsModal()
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "doc.on.doc")
                .font(.system(size: 10, weight: .bold))
              Text(L10n.t(.tonePresetSaveAsShort, language: lang))
                .font(.caption.weight(.bold))
            }
            .foregroundStyle(
              guitar.hasUnsavedChanges ? Color.white : LuminousPalette.inkPrimary(scheme)
            )
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background {
              if guitar.hasUnsavedChanges {
                Capsule().fill(LuminousPalette.playGradient)
              } else {
                Capsule().fill(LuminousPalette.pillMuted(scheme))
              }
            }
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.t(.tonePresetSaveAs, language: lang))
        } else {
          Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if guitar.saveCurrentPreset() {
              model.banner = L10n.f(
                .tonePresetSavedBanner, language: lang, guitar.editingPreset.name)
            }
          } label: {
            Text(L10n.t(.save, language: lang))
              .font(.caption.weight(.bold))
              .foregroundStyle(
                guitar.hasUnsavedChanges ? Color.white : LuminousPalette.inkSecondary(scheme)
              )
              .padding(.horizontal, 12)
              .frame(height: 28)
              .background {
                if guitar.hasUnsavedChanges {
                  Capsule().fill(LuminousPalette.playGradient)
                } else {
                  Capsule().fill(LuminousPalette.pillMuted(scheme))
                }
              }
          }
          .buttonStyle(.plain)
          .disabled(!guitar.hasUnsavedChanges)
          .opacity(guitar.hasUnsavedChanges ? 1 : 0.55)
        }
      }

      // Preset localized description
      let desc = guitar.editingPreset.description(in: lang)
      if !desc.isEmpty {
        Text(desc)
          .font(.caption)
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .fixedSize(horizontal: false, vertical: true)
          .lineSpacing(2)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .fill(LuminousPalette.pillMuted(scheme))
          }
      }

      // Isolated 30 Hz IN / OUT meters (does not invalidate parent ToneStudioView)
      ToneDualLevelMetersView(telemetry: guitar.telemetry) {
        guitar.clearInputClipLatch()
      }
    }
    .padding(13)
    .luminousCard(cornerRadius: 20)
  }

  private func categoryColor(_ c: TonePresetCategory) -> Color {
    switch c {
    case .jrock: return LuminousPalette.coral
    case .blues: return LuminousPalette.indigo
    case .clean: return LuminousPalette.emerald
    case .highGain: return LuminousPalette.amber
    case .custom: return LuminousPalette.violet
    }
  }

  // MARK: - Interactive 6-Block Signal Chain

  private var signalChainStrip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 4) {
        ForEach(Array(ToneSignalBlock.allCases.enumerated()), id: \.element.id) { idx, block in
          signalNode(block)
          if idx < ToneSignalBlock.allCases.count - 1 {
            Rectangle()
              .fill(LuminousPalette.glassBorder(scheme))
              .frame(width: 10, height: 1.5)
          }
        }
      }
      .padding(.horizontal, 2)
      .padding(.vertical, 2)
    }
  }

  private func signalNode(_ block: ToneSignalBlock) -> some View {
    let selected = selectedBlock == block
    let enabled = isBlockEnabled(block)
    return VStack(spacing: 4) {
      ZStack(alignment: .topTrailing) {
        Group {
          if block == .nam {
            AmpCabinetVectorIcon(size: 18, lineWidth: 1.8)
          } else {
            Image(systemName: blockIcon(block))
              .font(.system(size: 15, weight: .semibold))
          }
        }
        .foregroundStyle(
          enabled
            ? (selected ? LuminousPalette.accentText(scheme) : LuminousPalette.inkPrimary(scheme))
            : LuminousPalette.inkMuted(scheme).opacity(0.6)
        )
        .frame(width: 34, height: 24)

        Circle()
          .fill(enabled ? LuminousPalette.emerald : LuminousPalette.inkMuted(scheme).opacity(0.35))
          .frame(width: 6, height: 6)
          .offset(x: 2, y: -1)
      }

      Text(blockTitle(block))
        .font(.system(size: 10.5, weight: .bold))
        .foregroundStyle(
          selected ? LuminousPalette.accentText(scheme) : LuminousPalette.inkPrimary(scheme)
        )
        .lineLimit(1)

      Text(blockSubtitle(block))
        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
        .foregroundStyle(LuminousPalette.inkMuted(scheme))
        .lineLimit(1)
    }
    .frame(width: 66, height: 66)
    .background {
      RoundedRectangle(cornerRadius: 15, style: .continuous).fill(
        selected
          ? LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)
          : LuminousPalette.glassFill(scheme, strong: true))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 15, style: .continuous)
        .strokeBorder(
          selected ? LuminousPalette.coral.opacity(0.65) : LuminousPalette.glassBorder(scheme),
          lineWidth: selected ? 1.5 : 1)
    }
    .opacity(enabled ? 1.0 : 0.56)
    .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    .onTapGesture(count: 2) {
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      toggleBlockEnabled(block)
    }
    .onTapGesture(count: 1) {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      withAnimation(.spring(response: 0.25, dampingFraction: 0.84)) {
        selectedBlock = block
      }
    }
  }

  private func isBlockEnabled(_ block: ToneSignalBlock) -> Bool {
    let p = guitar.editingPreset
    switch block {
    case .gate: return p.gateEnabled
    case .drive: return p.driveEnabled
    case .nam: return p.ampEnabled
    case .cab: return p.cabEnabled
    case .eq: return p.eqEnabled || p.compEnabled
    case .space: return p.spaceEnabled && (p.delayEnabled || p.reverbEnabled)
    }
  }

  private func toggleBlockEnabled(_ block: ToneSignalBlock) {
    guitar.mutatePreset { p in
      switch block {
      case .gate: p.gateEnabled.toggle()
      case .drive: p.driveEnabled.toggle()
      case .nam: p.ampEnabled.toggle()
      case .cab: p.cabEnabled.toggle()
      case .eq: p.eqEnabled.toggle()
      case .space: p.spaceEnabled.toggle()
      }
    }
  }

  private func blockIcon(_ block: ToneSignalBlock) -> String {
    switch block {
    case .gate: return "shield.lefthalf.filled"
    case .drive: return "flame.fill"
    case .nam: return "waveform"
    case .cab: return "hifispeaker.fill"
    case .eq: return "slider.vertical.3"
    case .space: return "sparkles"
    }
  }

  private func blockTitle(_ block: ToneSignalBlock) -> String {
    switch block {
    case .gate: return L10n.t(.toneBlockGate, language: lang)
    case .drive: return L10n.t(.toneBlockDrive, language: lang)
    case .nam: return L10n.t(.toneBlockNam, language: lang)
    case .cab: return L10n.t(.toneBlockCab, language: lang)
    case .eq: return L10n.t(.toneBlockEq, language: lang)
    case .space: return L10n.t(.toneBlockSpace, language: lang)
    }
  }

  private func blockSubtitle(_ block: ToneSignalBlock) -> String {
    let p = guitar.editingPreset
    switch block {
    case .gate:
      return String(format: "%.0fdB", p.gateThresholdDb)
    case .drive:
      if !p.driveEnabled { return "OFF" }
      switch p.driveMode {
      case .builtInTS808: return "TS808"
      case .builtInBD2: return "BD-2"
      case .builtInRAT: return "RAT"
      case .builtInCleanBoost: return "Boost"
      case .pedalNam:
        return guitar.asset(id: p.pedalNamAssetID)?.stageLabel?.nonBlank ?? "NAM"
      }
    case .nam:
      let amp = guitar.asset(id: p.ampNamAssetID)
      return amp?.stageLabel?.nonBlank ?? amp?.tags.first ?? "AMP"
    case .cab:
      if !p.cabEnabled { return "BYP" }
      return guitar.asset(id: p.cabIrAssetID)?.tags.first ?? "IR"
    case .eq:
      return p.compEnabled ? "EQ+C" : "4-Band"
    case .space:
      if !p.spaceEnabled { return "OFF" }
      if p.delayEnabled && p.reverbEnabled { return "Dly+Rev" }
      if p.delayEnabled { return "Delay" }
      if p.reverbEnabled { return "Reverb" }
      return "OFF"
    }
  }

  // MARK: - Focused Block Inspector Card

  private var focusedInspectorCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      switch selectedBlock {
      case .gate: gateInspector
      case .drive: driveInspector
      case .nam: namInspector
      case .cab: cabInspector
      case .eq: eqInspector
      case .space: spaceInspector
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .luminousCard(cornerRadius: 20)
  }

  private func inspectorHeader(
    title: String, enabled: Bool, onToggle: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 8) {
      Text(title)
        .font(.subheadline.weight(.bold))
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
      Spacer()
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onToggle()
      } label: {
        LuminousTogglePill(isOn: enabled)
      }
      .buttonStyle(.plain)
    }
  }

  private func parameterSlider(
    title: String,
    valueText: String,
    value: Double,
    range: ClosedRange<Double>,
    dimmed: Bool = false,
    onChanged: @escaping (Double) -> Void
  ) -> some View {
    VStack(spacing: 4) {
      HStack {
        Text(title)
          .font(.caption.weight(.semibold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        Spacer()
        Text(valueText)
          .font(.caption.weight(.bold).monospacedDigit())
          .foregroundStyle(
            dimmed ? LuminousPalette.inkMuted(scheme) : LuminousPalette.accentText(scheme))
      }
      LuminousGradientSlider(
        value: value, range: range, dimmed: dimmed, onChanged: onChanged, onEnded: {})
    }
  }

  // MARK: Gate Inspector

  private var gateInspector: some View {
    let p = guitar.editingPreset
    return Group {
      inspectorHeader(title: L10n.t(.toneGateTitle, language: lang), enabled: p.gateEnabled) {
        guitar.mutatePreset { $0.gateEnabled.toggle() }
      }
      parameterSlider(
        title: L10n.t(.toneGateThreshold, language: lang),
        valueText: String(format: "%.0f dB", p.gateThresholdDb),
        value: Double(p.gateThresholdDb),
        range: -80.0...(-20.0),
        dimmed: !p.gateEnabled
      ) { v in
        guitar.mutatePreset { $0.gateThresholdDb = Float(v.rounded()) }
      }
      parameterSlider(
        title: L10n.t(.toneGateRelease, language: lang),
        valueText: String(format: "%.0f ms", p.gateReleaseMs),
        value: Double(p.gateReleaseMs),
        range: 20.0...300.0,
        dimmed: !p.gateEnabled
      ) { v in
        guitar.mutatePreset { $0.gateReleaseMs = Float((v / 5.0).rounded() * 5.0) }
      }

      Divider().overlay(LuminousPalette.glassBorder(scheme))

      Button {
        showIOSheet = true
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "cable.connector")
            .foregroundStyle(LuminousPalette.accentText(scheme))
          VStack(alignment: .leading, spacing: 1) {
            Text(L10n.t(.toneCalibrateLink, language: lang))
              .font(.caption.weight(.bold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            Text(
              "\(guitar.ioSettings.interfacePreset.displayName) · +\(String(format: "%.1f", guitar.ioSettings.interfaceDbu)) dBu"
            )
            .font(.caption2.monospacedDigit())
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
          Spacer()
          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
        }
        .padding(10)
        .background {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(LuminousPalette.pillMuted(scheme))
        }
      }
      .buttonStyle(.plain)
    }
  }

  // MARK: Multi-Mode Drive Inspector

  private var driveInspector: some View {
    let p = guitar.editingPreset
    let activePedal = guitar.asset(id: p.pedalNamAssetID)
    return Group {
      inspectorHeader(title: L10n.t(.toneDriveTitle, language: lang), enabled: p.driveEnabled) {
        guitar.mutatePreset { $0.driveEnabled.toggle() }
      }

      // 5-way Drive selector: Built-in TS808 / BD-2 / RAT / Boost / Pedal NAM
      HStack(spacing: 5) {
        driveModeButton(.builtInTS808, title: L10n.t(.toneDriveModeTS808, language: lang))
        driveModeButton(.builtInBD2, title: L10n.t(.toneDriveModeBD2, language: lang))
        driveModeButton(.builtInRAT, title: L10n.t(.toneDriveModeRAT, language: lang))
        driveModeButton(.builtInCleanBoost, title: L10n.t(.toneDriveModeCleanBoost, language: lang))
        driveModeButton(.pedalNam, title: L10n.t(.toneDriveModePedalNam, language: lang))
      }

      if p.driveMode == .pedalNam {
        assetBannerCard(
          asset: activePedal,
          fallbackTitle: L10n.t(.tonePickBuiltInPedal, language: lang),
          info: guitar.activePedalInfo,
          pickBuiltInTitle: L10n.t(.tonePickBuiltInPedal, language: lang),
          slot: .pedal)

        gearStageStrip(for: activePedal, slot: .pedal, dimmed: !p.driveEnabled)

        parameterSlider(
          title: L10n.t(.tonePedalNamInput, language: lang),
          valueText: String(format: "%+.1f dB", p.pedalNamInputDb),
          value: Double(p.pedalNamInputDb),
          range: -12.0...12.0,
          dimmed: !p.driveEnabled
        ) { v in
          guitar.mutatePreset { $0.pedalNamInputDb = Float((v * 2.0).rounded() / 2.0) }
        }

        let tonePct = Int((p.pedalNamTone * 100).rounded())
        let toneText = abs(p.pedalNamTone - 0.5) < 0.015 ? "50% · 0 dB" : "\(tonePct)%"
        parameterSlider(
          title: L10n.t(.tonePedalNamTone, language: lang),
          valueText: toneText,
          value: Double(p.pedalNamTone),
          range: 0.0...1.0,
          dimmed: !p.driveEnabled
        ) { v in
          let snapped = abs(v - 0.5) < 0.015 ? 0.5 : v
          guitar.mutatePreset { $0.pedalNamTone = Float(snapped) }
        }

        parameterSlider(
          title: L10n.t(.tonePedalNamMix, language: lang),
          valueText: "\(Int((p.pedalNamMix * 100).rounded()))%",
          value: Double(p.pedalNamMix),
          range: 0.0...1.0,
          dimmed: !p.driveEnabled
        ) { v in
          guitar.mutatePreset { $0.pedalNamMix = Float((v * 100).rounded() / 100) }
        }
      } else {
        parameterSlider(
          title: L10n.t(.toneDriveAmount, language: lang),
          valueText: "\(Int((p.driveAmount * 100).rounded()))%",
          value: Double(p.driveAmount),
          range: 0.0...1.0,
          dimmed: !p.driveEnabled
        ) { v in
          guitar.mutatePreset { $0.driveAmount = Float(v) }
        }
        if p.driveMode != .builtInCleanBoost {
          parameterSlider(
            title: L10n.t(.toneDriveTone, language: lang),
            valueText: "\(Int((p.driveTone * 100).rounded()))%",
            value: Double(p.driveTone),
            range: 0.0...1.0,
            dimmed: !p.driveEnabled
          ) { v in
            guitar.mutatePreset { $0.driveTone = Float(v) }
          }
        }
      }

      parameterSlider(
        title: L10n.t(.toneDriveLevel, language: lang),
        valueText: String(format: "%+.1f dB", p.driveLevelDb),
        value: Double(p.driveLevelDb),
        range: -12.0...12.0,
        dimmed: !p.driveEnabled
      ) { v in
        guitar.mutatePreset { $0.driveLevelDb = Float((v * 2.0).rounded() / 2.0) }
      }
    }
  }

  private func driveModeButton(_ mode: ToneDriveMode, title: String) -> some View {
    let active = guitar.editingPreset.driveMode == mode
    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      guitar.mutatePreset { p in
        p.driveMode = mode
        if mode == .pedalNam && p.pedalNamAssetID == nil {
          p.pedalNamAssetID = "builtin.pedal.ts9_mid"
        }
      }
    } label: {
      Text(title)
        .font(.system(size: 10.5, weight: .bold))
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .foregroundStyle(active ? Color.white : LuminousPalette.inkPrimary(scheme))
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(
              active
                ? AnyShapeStyle(LuminousPalette.playGradient)
                : AnyShapeStyle(LuminousPalette.pillMuted(scheme)))
        }
    }
    .buttonStyle(.plain)
  }

  // MARK: NAM Amp Inspector

  private var namInspector: some View {
    let p = guitar.editingPreset
    let activeAmp = guitar.asset(id: p.ampNamAssetID)
    return Group {
      inspectorHeader(title: L10n.t(.toneNamTitle, language: lang), enabled: p.ampEnabled) {
        guitar.mutatePreset { $0.ampEnabled.toggle() }
      }

      assetBannerCard(
        asset: activeAmp,
        fallbackTitle: L10n.t(.tonePickBuiltInAmp, language: lang),
        info: guitar.activeAmpInfo,
        pickBuiltInTitle: L10n.t(.tonePickBuiltInAmp, language: lang),
        slot: .amp)

      gearStageStrip(for: activeAmp, slot: .amp, dimmed: !p.ampEnabled)

      parameterSlider(
        title: L10n.t(.toneInputTrim, language: lang),
        valueText: String(format: "%+.1f dB", p.ampInputTrimDb),
        value: Double(p.ampInputTrimDb),
        range: -12.0...18.0,
        dimmed: !p.ampEnabled
      ) { v in
        guitar.mutatePreset { $0.ampInputTrimDb = Float((v * 2.0).rounded() / 2.0) }
      }

      parameterSlider(
        title: L10n.t(.toneOutputLevel, language: lang),
        valueText: String(format: "%+.1f dB", p.ampOutputDb),
        value: Double(p.ampOutputDb),
        range: -24.0...12.0,
        dimmed: !p.ampEnabled
      ) { v in
        guitar.mutatePreset { $0.ampOutputDb = Float((v * 2.0).rounded() / 2.0) }
      }

      if guitar.activeAmpInfo?.isSlimmable == true {
        parameterSlider(
          title: L10n.t(.toneSlimQuality, language: lang),
          valueText: "\(Int((p.ampSlimRatio * 100).rounded()))%",
          value: Double(p.ampSlimRatio),
          range: 0.25...1.0,
          dimmed: !p.ampEnabled
        ) { v in
          guitar.mutatePreset { $0.ampSlimRatio = Float(v) }
        }
      }
    }
  }

  // MARK: IR Cabinet Inspector

  private var cabInspector: some View {
    let p = guitar.editingPreset
    let ampIsFullRig = guitar.asset(id: p.ampNamAssetID)?.kind == .fullRig
    return Group {
      inspectorHeader(title: L10n.t(.toneCabTitle, language: lang), enabled: p.cabEnabled) {
        guitar.mutatePreset { $0.cabEnabled.toggle() }
      }

      if ampIsFullRig {
        HStack(spacing: 8) {
          Image(systemName: "info.circle.fill")
            .foregroundStyle(LuminousPalette.indigo)
          Text(L10n.t(.toneCabFullRigHint, language: lang))
            .font(.caption2)
            .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(LuminousPalette.indigo.opacity(0.12))
        }
      }

      assetBannerCard(
        asset: guitar.asset(id: p.cabIrAssetID),
        fallbackTitle: L10n.t(.tonePickBuiltInIr, language: lang),
        info: nil,
        pickBuiltInTitle: L10n.t(.tonePickBuiltInIr, language: lang),
        slot: .ir)

      parameterSlider(
        title: L10n.t(.toneCabHpf, language: lang),
        valueText: String(format: "%.0f Hz", p.cabHpfHz),
        value: Double(p.cabHpfHz),
        range: 20.0...250.0,
        dimmed: !p.cabEnabled
      ) { v in
        guitar.mutatePreset { $0.cabHpfHz = Float((v / 5.0).rounded() * 5.0) }
      }

      parameterSlider(
        title: L10n.t(.toneCabLpf, language: lang),
        valueText: String(format: "%.0f Hz", p.cabLpfHz),
        value: Double(p.cabLpfHz),
        range: 3500.0...16000.0,
        dimmed: !p.cabEnabled
      ) { v in
        guitar.mutatePreset { $0.cabLpfHz = Float((v / 100.0).rounded() * 100.0) }
      }

      Button {
        guitar.mutatePreset { $0.cabSteepLpf.toggle() }
      } label: {
        HStack {
          Text(L10n.t(.toneCabSteepLpf, language: lang))
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          Spacer()
          LuminousTogglePill(isOn: p.cabSteepLpf)
        }
      }
      .buttonStyle(.plain)

      parameterSlider(
        title: L10n.t(.toneCabLevel, language: lang),
        valueText: String(format: "%+.1f dB", p.cabLevelDb),
        value: Double(p.cabLevelDb),
        range: -12.0...12.0,
        dimmed: !p.cabEnabled
      ) { v in
        guitar.mutatePreset { $0.cabLevelDb = Float((v * 2.0).rounded() / 2.0) }
      }
    }
  }

  // MARK: EQ & Post-Comp Inspector

  private var eqInspector: some View {
    let p = guitar.editingPreset
    return Group {
      inspectorHeader(title: L10n.t(.toneEqTitle, language: lang), enabled: p.eqEnabled) {
        guitar.mutatePreset { $0.eqEnabled.toggle() }
      }

      parameterSlider(
        title: L10n.t(.toneEqBass, language: lang),
        valueText: String(format: "%+.1f dB", p.eqBassDb),
        value: Double(p.eqBassDb),
        range: -12.0...12.0,
        dimmed: !p.eqEnabled
      ) { v in guitar.mutatePreset { $0.eqBassDb = Float((v * 2.0).rounded() / 2.0) } }

      parameterSlider(
        title: L10n.t(.toneEqMid, language: lang),
        valueText: String(format: "%+.1f dB", p.eqMidDb),
        value: Double(p.eqMidDb),
        range: -12.0...12.0,
        dimmed: !p.eqEnabled
      ) { v in guitar.mutatePreset { $0.eqMidDb = Float((v * 2.0).rounded() / 2.0) } }

      parameterSlider(
        title: L10n.t(.toneEqTreble, language: lang),
        valueText: String(format: "%+.1f dB", p.eqTrebleDb),
        value: Double(p.eqTrebleDb),
        range: -12.0...12.0,
        dimmed: !p.eqEnabled
      ) { v in guitar.mutatePreset { $0.eqTrebleDb = Float((v * 2.0).rounded() / 2.0) } }

      parameterSlider(
        title: L10n.t(.toneEqPresence, language: lang),
        valueText: String(format: "%+.1f dB", p.eqPresenceDb),
        value: Double(p.eqPresenceDb),
        range: -12.0...12.0,
        dimmed: !p.eqEnabled
      ) { v in guitar.mutatePreset { $0.eqPresenceDb = Float((v * 2.0).rounded() / 2.0) } }

      Divider().overlay(LuminousPalette.glassBorder(scheme))

      Button {
        guitar.mutatePreset { $0.compEnabled.toggle() }
      } label: {
        HStack {
          Text(L10n.t(.toneCompEnable, language: lang))
            .font(.caption.weight(.bold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          Spacer()
          LuminousTogglePill(isOn: p.compEnabled)
        }
      }
      .buttonStyle(.plain)

      if p.compEnabled {
        parameterSlider(
          title: L10n.t(.toneCompThreshold, language: lang),
          valueText: String(format: "%.0f dB", p.compThresholdDb),
          value: Double(p.compThresholdDb),
          range: -36.0...0.0
        ) { v in guitar.mutatePreset { $0.compThresholdDb = Float(v.rounded()) } }

        parameterSlider(
          title: L10n.t(.toneCompRatio, language: lang),
          valueText: String(format: "%.1f:1", p.compRatio),
          value: Double(p.compRatio),
          range: 1.5...10.0
        ) { v in guitar.mutatePreset { $0.compRatio = Float((v * 2.0).rounded() / 2.0) } }
      }
    }
  }

  // MARK: Space (Delay + Reverb) Inspector

  private var spaceInspector: some View {
    let p = guitar.editingPreset
    let effDelayMs = p.effectiveDelayMs(trackBPM: guitar.currentTrackBPM)
    return Group {
      inspectorHeader(title: L10n.t(.toneSpaceTitle, language: lang), enabled: p.spaceEnabled) {
        guitar.mutatePreset { $0.spaceEnabled.toggle() }
      }

      // Delay subsection
      HStack(spacing: 8) {
        Text(L10n.t(.toneDelayEnable, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        Spacer()
        Button {
          guitar.mutatePreset { $0.delayPingPong.toggle() }
        } label: {
          PillLabel(
            text: L10n.t(.toneDelayPingPong, language: lang),
            active: p.delayPingPong && p.delayEnabled)
        }
        .buttonStyle(.plain)

        Button {
          guitar.mutatePreset { $0.delayEnabled.toggle() }
        } label: {
          LuminousTogglePill(isOn: p.delayEnabled)
        }
        .buttonStyle(.plain)
      }

      if p.delayEnabled {
        HStack(spacing: 6) {
          Button {
            guitar.mutatePreset { $0.delaySyncBpm.toggle() }
          } label: {
            PillLabel(
              text: L10n.t(.toneDelaySyncBpm, language: lang),
              systemImage: "metronome",
              active: p.delaySyncBpm)
          }
          .buttonStyle(.plain)

          if p.delaySyncBpm {
            ForEach(DelaySubdivision.allCases, id: \.self) { sub in
              let active = p.delaySubdivision == sub
              Button {
                guitar.mutatePreset { $0.delaySubdivision = sub }
              } label: {
                Text(sub.shortLabel)
                  .font(.caption2.weight(.bold).monospacedDigit())
                  .foregroundStyle(active ? Color.white : LuminousPalette.inkPrimary(scheme))
                  .padding(.horizontal, 9)
                  .padding(.vertical, 5)
                  .background {
                    Capsule().fill(
                      active
                        ? AnyShapeStyle(LuminousPalette.playGradient)
                        : AnyShapeStyle(LuminousPalette.pillMuted(scheme)))
                  }
              }
              .buttonStyle(.plain)
            }
            Spacer()
            Text(String(format: "%.0fms", effDelayMs))
              .font(.caption2.weight(.bold).monospacedDigit())
              .foregroundStyle(LuminousPalette.accentText(scheme))
          }
        }

        if !p.delaySyncBpm {
          parameterSlider(
            title: L10n.t(.toneDelayTime, language: lang),
            valueText: String(format: "%.0f ms", p.delayTimeMs),
            value: Double(p.delayTimeMs),
            range: 40.0...1000.0,
            dimmed: !p.spaceEnabled
          ) { v in guitar.mutatePreset { $0.delayTimeMs = Float((v / 5.0).rounded() * 5.0) } }
        }

        parameterSlider(
          title: L10n.t(.toneDelayFeedback, language: lang),
          valueText: "\(Int((p.delayFeedback * 100).rounded()))%",
          value: Double(p.delayFeedback),
          range: 0.0...0.85,
          dimmed: !p.spaceEnabled
        ) { v in guitar.mutatePreset { $0.delayFeedback = Float(v) } }

        parameterSlider(
          title: L10n.t(.toneDelayTone, language: lang),
          valueText: String(format: "%.0f Hz", p.delayToneHz),
          value: Double(p.delayToneHz),
          range: 1200.0...10000.0,
          dimmed: !p.spaceEnabled
        ) { v in guitar.mutatePreset { $0.delayToneHz = Float((v / 100.0).rounded() * 100.0) } }

        parameterSlider(
          title: L10n.t(.toneDelayMix, language: lang),
          valueText: "\(Int((p.delayMix * 100).rounded()))%",
          value: Double(p.delayMix),
          range: 0.0...0.65,
          dimmed: !p.spaceEnabled
        ) { v in guitar.mutatePreset { $0.delayMix = Float(v) } }
      }

      Divider().overlay(LuminousPalette.glassBorder(scheme))

      // Reverb subsection
      HStack {
        Text(L10n.t(.toneReverbEnable, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        Spacer()
        Button {
          guitar.mutatePreset { $0.reverbEnabled.toggle() }
        } label: {
          LuminousTogglePill(isOn: p.reverbEnabled)
        }
        .buttonStyle(.plain)
      }

      if p.reverbEnabled {
        parameterSlider(
          title: L10n.t(.toneReverbDecay, language: lang),
          valueText: "\(Int((p.reverbDecay * 100).rounded()))%",
          value: Double(p.reverbDecay),
          range: 0.10...0.92,
          dimmed: !p.spaceEnabled
        ) { v in guitar.mutatePreset { $0.reverbDecay = Float(v) } }

        parameterSlider(
          title: L10n.t(.toneReverbDamping, language: lang),
          valueText: "\(Int((p.reverbDamping * 100).rounded()))%",
          value: Double(p.reverbDamping),
          range: 0.0...0.90,
          dimmed: !p.spaceEnabled
        ) { v in guitar.mutatePreset { $0.reverbDamping = Float(v) } }

        parameterSlider(
          title: L10n.t(.toneReverbMix, language: lang),
          valueText: "\(Int((p.reverbMix * 100).rounded()))%",
          value: Double(p.reverbMix),
          range: 0.0...0.65,
          dimmed: !p.spaceEnabled
        ) { v in guitar.mutatePreset { $0.reverbMix = Float(v) } }
      }
    }
  }

  // MARK: Inline Gear Family Stage Strip

  @ViewBuilder
  private func gearStageStrip(
    for asset: ToneAssetDescriptor?, slot: ToneAssetKind, dimmed: Bool
  ) -> some View {
    let stages = guitar.familyStages(for: asset, inSlot: slot)
    if let asset, stages.count >= 2 {
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 6) {
          Text(L10n.t(.toneGearStagesHeader, language: lang))
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          Spacer()
          Text(asset.displayFamilyName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .lineLimit(1)
        }

        if stages.count <= 4 {
          HStack(spacing: 6) {
            ForEach(stages) { stage in
              stagePill(stage: stage, isActive: stage.id == asset.id, slot: slot)
                .frame(maxWidth: .infinity)
            }
          }
        } else {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(stages) { stage in
                stagePill(stage: stage, isActive: stage.id == asset.id, slot: slot)
              }
            }
          }
        }
      }
      .padding(10)
      .background {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
          .fill(LuminousPalette.pillMuted(scheme))
      }
      .overlay {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
          .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 0.75)
      }
      .opacity(dimmed ? 0.55 : 1.0)
    }
  }

  private func stagePill(
    stage: ToneAssetDescriptor, isActive: Bool, slot: ToneAssetKind
  ) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      guitar.selectStage(
        stage, inSlot: (slot == .amp || slot == .fullRig) ? stage.kind : slot)
    } label: {
      Text(stage.displayStageLabel)
        .font(.system(size: 11, weight: isActive ? .bold : .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .foregroundStyle(isActive ? Color.white : LuminousPalette.inkPrimary(scheme))
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background {
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(
              isActive
                ? AnyShapeStyle(LuminousPalette.playGradient)
                : AnyShapeStyle(LuminousPalette.glassFill(scheme, strong: true)))
        }
        .overlay {
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(
              isActive ? Color.white.opacity(0.26) : LuminousPalette.glassBorder(scheme),
              lineWidth: 0.75)
        }
    }
    .buttonStyle(.plain)
  }

  // MARK: Shared Asset Card inside Inspector

  private func assetBannerCard(
    asset: ToneAssetDescriptor?,
    fallbackTitle: String,
    info: MiniPlayerNamModelInfo?,
    pickBuiltInTitle: String,
    slot: ToneAssetKind
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        ToneAssetArtworkView(
          asset: asset,
          localImageURL: guitar.assetImageURL(for: asset),
          size: 48)

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(asset?.name ?? fallbackTitle)
              .font(.subheadline.weight(.bold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .lineLimit(1)
            if guitar.isLoadingAssets {
              ProgressView().controlSize(.mini).tint(LuminousPalette.coral)
            }
          }
          if let asset {
            let metaLine: String = {
              var parts = [asset.author]
              if let info {
                parts.append(info.architecture)
                if info.hasInputLevelDbu {
                  parts.append(String(format: "+%.1f dBu", info.inputLevelDbu))
                }
              } else {
                parts.append(asset.architecture)
              }
              return parts.joined(separator: " · ")
            }()
            Text(metaLine)
              .font(.caption2.monospacedDigit())
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
              .lineLimit(1)
          }
        }
        Spacer()
      }

      if let summary = asset?.summary(in: lang), !summary.isEmpty {
        Text(summary)
          .font(.caption2)
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .fixedSize(horizontal: false, vertical: true)
          .lineSpacing(2)
      }

      HStack(spacing: 6) {
        Button {
          assetPickerRequest = AssetSheetRequest(slot: slot)
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "books.vertical.fill")
              .font(.system(size: 11, weight: .semibold))
            Text(pickBuiltInTitle)
              .font(.caption2.weight(.bold))
              .lineLimit(1)
          }
          .foregroundStyle(.white)
          .padding(.horizontal, 10)
          .frame(height: 32)
          .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .fill(LuminousPalette.playGradient))
        }
        .buttonStyle(.plain)

        Button {
          tone3000Request = Tone3000SheetRequest(slot: slot)
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "globe")
              .font(.system(size: 11, weight: .semibold))
            Text("TONE3000")
              .font(.caption2.weight(.bold))
              .lineLimit(1)
          }
          .foregroundStyle(LuminousPalette.accentText(scheme))
          .padding(.horizontal, 10)
          .frame(height: 32)
          .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)))
        }
        .buttonStyle(.plain)

        Button {
          fileImportRequest = AssetSheetRequest(slot: slot)
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "folder.badge.plus")
              .font(.system(size: 11, weight: .semibold))
            Text(L10n.t(.toneImportLocalFile, language: lang))
              .font(.caption2.weight(.bold))
              .lineLimit(1)
          }
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .padding(.horizontal, 10)
          .frame(height: 32)
          .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .fill(LuminousPalette.pillMuted(scheme)))
        }
        .buttonStyle(.plain)
      }
    }
    .padding(11)
    .background {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .fill(LuminousPalette.pillMuted(scheme))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 0.75)
    }
  }

  // MARK: - Hands-Free DI Audition Looper Card

  private var diAuditionCard: some View {
    let isAuditioning = guitar.auditionMode != .liveInput
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "waveform.path.ecg")
          .font(.system(size: 14, weight: .bold))
          .foregroundStyle(LuminousPalette.accentText(scheme))
        VStack(alignment: .leading, spacing: 1) {
          Text(L10n.t(.toneAuditionTitle, language: lang))
            .font(.caption.weight(.bold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          Text(L10n.t(.toneAuditionSubtitle, language: lang))
            .font(.caption2)
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .lineLimit(1)
        }
        Spacer()
        if isAuditioning {
          Button {
            guitar.setAuditionMode(.liveInput)
          } label: {
            PillLabel(
              text: L10n.t(.toneAuditionStop, language: lang),
              systemImage: "stop.fill",
              active: true,
              tint: LuminousPalette.crimson)
          }
          .buttonStyle(.plain)
        }
      }

      // Official MIT TONE3000 Studio Guitar DI Loops
      HStack(spacing: 6) {
        auditionRiffPill(.builtInJRock, title: L10n.t(.toneAuditionJRock, language: lang))
        auditionRiffPill(.builtInLead, title: L10n.t(.toneAuditionLead, language: lang))
        auditionRiffPill(.builtInBlues, title: L10n.t(.toneAuditionBlues, language: lang))
        auditionRiffPill(.builtInClean, title: L10n.t(.toneAuditionClean, language: lang))
      }

      // Isolated 15s User Live DI Recorder & Playback (observes telemetry.recordedDISeconds)
      ToneRecordedDIRow(telemetry: guitar.telemetry, guitar: guitar)
    }
    .padding(13)
    .luminousCard(cornerRadius: 20)
  }

  private func auditionRiffPill(_ mode: ToneAuditionMode, title: String) -> some View {
    let active = guitar.auditionMode == mode
    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      guitar.setAuditionMode(active ? .liveInput : mode)
    } label: {
      HStack(spacing: 4) {
        Image(systemName: active ? "stop.fill" : "play.fill")
          .font(.system(size: 10, weight: .bold))
        Text(title)
          .font(.caption.weight(.bold))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
      }
      .foregroundStyle(active ? Color.white : LuminousPalette.inkPrimary(scheme))
      .frame(maxWidth: .infinity)
      .frame(height: 34)
      .background {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .fill(
            active
              ? AnyShapeStyle(LuminousPalette.playGradient)
              : AnyShapeStyle(LuminousPalette.pillMuted(scheme)))
      }
    }
    .buttonStyle(.plain)
  }

  // MARK: - Preset Action Sheet (Bespoke Luminous Glass Modals, Zero System Alerts)

  private func presentSaveAsModal() {
    let p = guitar.editingPreset
    modals.presentInput(
      LuminousInputConfig(
        title: L10n.t(.tonePresetSaveAs, language: lang),
        placeholder: L10n.t(.tonePresetSaveAsPlaceholder, language: lang),
        initialText: p.name + " Custom",
        confirmTitle: L10n.t(.save, language: lang)
      ) { name, _ in
        let created = guitar.saveAsNewPreset(name: name)
        model.banner = L10n.f(.tonePresetSavedBanner, language: lang, created.name)
      })
  }

  private func presentPresetActionSheet() {
    let p = guitar.editingPreset
    var items: [LuminousActionSheetItem] = [
      LuminousActionSheetItem(
        title: L10n.t(.tonePresetSaveAs, language: lang),
        systemImage: "doc.on.doc"
      ) {
        presentSaveAsModal()
      }
    ]

    // Built-in presets are strictly read-only and cannot be renamed or deleted.
    if !p.isBuiltIn {
      items.append(
        LuminousActionSheetItem(
          title: L10n.t(.rename, language: lang),
          systemImage: "pencil"
        ) {
          modals.presentInput(
            LuminousInputConfig(
              title: L10n.t(.rename, language: lang),
              placeholder: L10n.t(.tonePresetSaveAsPlaceholder, language: lang),
              initialText: p.name,
              confirmTitle: L10n.t(.save, language: lang)
            ) { name, _ in
              _ = guitar.renameCurrentPreset(to: name)
            })
        })
    }

    items.append(contentsOf: [
      LuminousActionSheetItem(
        title: L10n.t(.tonePresetExportCurrent, language: lang),
        systemImage: "square.and.arrow.up"
      ) {
        if let url = guitar.exportPresetsFile(onlyCurrent: true, embedCustomAssets: true) {
          shareFileItem = ShareFileItem(url: url)
        }
      },
      LuminousActionSheetItem(
        title: L10n.t(.tonePresetExportAll, language: lang),
        systemImage: "tray.and.arrow.up"
      ) {
        if let url = guitar.exportPresetsFile(onlyCurrent: false, embedCustomAssets: false) {
          shareFileItem = ShareFileItem(url: url)
        }
      },
      LuminousActionSheetItem(
        title: L10n.t(.tonePresetImportFile, language: lang),
        systemImage: "square.and.arrow.down"
      ) {
        showInterchangeImporter = true
      },
    ])

    if guitar.hasUnsavedChanges {
      items.append(
        LuminousActionSheetItem(
          title: L10n.t(.tonePresetRevert, language: lang),
          systemImage: "arrow.uturn.backward"
        ) {
          if guitar.revertUnsavedChanges() {
            model.banner = L10n.f(
              .tonePresetRevertedBanner, language: lang, guitar.editingPreset.name)
          }
        })
    }

    if !p.isBuiltIn {
      items.append(
        LuminousActionSheetItem(
          title: L10n.t(.delete, language: lang),
          systemImage: "trash",
          isDestructive: true
        ) {
          modals.presentConfirm(
            LuminousConfirmConfig(
              title: L10n.f(.tonePresetDeleteConfirmTitle, language: lang, p.name),
              message: L10n.t(.tonePresetDeleteConfirmMsg, language: lang),
              confirmTitle: L10n.t(.delete, language: lang),
              isDestructive: true
            ) {
              _ = guitar.deleteCurrentPreset()
            })
        })
    }

    modals.presentActionSheet(
      LuminousActionSheetConfig(
        title: p.name,
        subtitle: guitar.asset(id: p.ampNamAssetID)?.name,
        items: items
      ))
  }
}

// MARK: - Isolated 30 Hz Telemetry Subviews (Zero Parent Invalidation)

private struct ToneDualLevelMetersView: View {
  @ObservedObject var telemetry: GuitarTelemetry
  @Environment(\.colorScheme) private var scheme
  let onClearClip: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      levelMeter(
        label: "IN",
        level: telemetry.inputLevel,
        peakDb: telemetry.inputPeakDb,
        alertBadge: telemetry.inputClipped ? "CLIP" : nil,
        alertColor: LuminousPalette.crimson)
      levelMeter(
        label: "OUT",
        level: telemetry.outputLevel,
        peakDb: telemetry.outputPeakDb,
        alertBadge: telemetry.limiterActive ? "LIM" : nil,
        alertColor: LuminousPalette.gold)
    }
    .contentShape(Rectangle())
    .onTapGesture { onClearClip() }
  }

  /// Logarithmic dBFS level meter (`level` is 0...1 over -60...0 dBFS via `AudioMeterMath`).
  private func levelMeter(
    label: String, level: Float, peakDb: Float, alertBadge: String?, alertColor: Color
  ) -> some View {
    let clamped = CGFloat(min(1.0, max(0.0, Double(level))))
    return HStack(spacing: 6) {
      Text(label)
        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
        .foregroundStyle(LuminousPalette.inkMuted(scheme))
        .frame(width: 24, alignment: .leading)

      GeometryReader { geo in
        let w = geo.size.width
        ZStack(alignment: .leading) {
          Capsule()
            .fill(LuminousPalette.pillMuted(scheme))
          // Full-width dB-zone gradient revealed up to the current level so colors stay
          // anchored to real dBFS zones: emerald -60..-18, gold -9, coral -3, crimson 0 dBFS.
          Capsule()
            .fill(
              LinearGradient(
                stops: [
                  .init(color: LuminousPalette.emerald, location: 0.0),
                  .init(color: LuminousPalette.emerald, location: 0.70),
                  .init(color: LuminousPalette.gold, location: 0.85),
                  .init(color: LuminousPalette.coral, location: 0.95),
                  .init(color: LuminousPalette.crimson, location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing)
            )
            .frame(width: w)
            .mask(alignment: .leading) {
              Rectangle().frame(width: max(0, w * clamped))
            }
        }
      }
      .frame(height: 8)

      Group {
        if let alertBadge {
          Text(alertBadge)
            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(alertColor))
        } else {
          Text(AudioMeterMath.formatDb(peakDb))
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .lineLimit(1)
        }
      }
      .frame(minWidth: 30, alignment: .trailing)
    }
    .frame(maxWidth: .infinity)
  }
}

private struct ToneChromaticTunerCard: View {
  @ObservedObject var telemetry: GuitarTelemetry
  @ObservedObject var guitar: GuitarRigController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  var body: some View {
    let inTune = telemetry.tunerValid && abs(telemetry.tunerCents) <= 3.0
    let clampedCents = max(-50.0, min(50.0, Double(telemetry.tunerCents)))
    let normalized = (clampedCents + 50.0) / 100.0

    VStack(spacing: 10) {
      HStack(spacing: 10) {
        Text(telemetry.tunerValid ? telemetry.tunerNoteLabel : "--")
          .font(.system(size: 28, weight: .heavy, design: .monospaced))
          .foregroundStyle(
            inTune ? LuminousPalette.emerald : LuminousPalette.inkPrimary(scheme)
          )
          .frame(minWidth: 52, alignment: .leading)

        VStack(alignment: .leading, spacing: 2) {
          if telemetry.tunerValid {
            Text(String(format: "%.1f Hz", telemetry.tunerFrequencyHz))
              .font(.caption.weight(.bold).monospacedDigit())
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            Text(
              inTune
                ? L10n.t(.toneTunerInTune, language: lang)
                : String(format: "%+.0f¢", telemetry.tunerCents)
            )
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(inTune ? LuminousPalette.emerald : LuminousPalette.accentText(scheme))
          } else {
            Text(L10n.t(.toneTunerTitle, language: lang))
              .font(.caption.weight(.bold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            Text(L10n.t(.toneTunerWaiting, language: lang))
              .font(.caption2)
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
        }

        Spacer()

        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          guitar.tunerMute.toggle()
        } label: {
          PillLabel(
            text: L10n.t(.toneTunerMute, language: lang),
            systemImage: guitar.tunerMute ? "speaker.slash.fill" : "speaker.wave.2",
            active: guitar.tunerMute,
            tint: LuminousPalette.crimson)
        }
        .buttonStyle(.plain)
      }

      GeometryReader { geo in
        let w = geo.size.width
        ZStack(alignment: .leading) {
          Capsule()
            .fill(LuminousPalette.pillMuted(scheme))
            .frame(height: 8)

          Rectangle()
            .fill(LuminousPalette.emerald.opacity(0.85))
            .frame(width: 2.5, height: 14)
            .offset(x: w * 0.5 - 1.25)

          if telemetry.tunerValid {
            Capsule()
              .fill(inTune ? LuminousPalette.emerald : LuminousPalette.coral)
              .frame(width: 14, height: 12)
              .shadow(
                color: (inTune ? LuminousPalette.emerald : LuminousPalette.coral).opacity(0.65),
                radius: 6
              )
              .offset(x: max(0, min(w - 14, w * CGFloat(normalized) - 7)))
              .animation(.easeOut(duration: 0.08), value: normalized)
          }
        }
        .frame(height: 16)
      }
      .frame(height: 16)
    }
    .padding(13)
    .luminousCard(cornerRadius: 20)
  }
}

private struct ToneRecordedDIRow: View {
  @ObservedObject var telemetry: GuitarTelemetry
  @ObservedObject var guitar: GuitarRigController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  var body: some View {
    HStack(spacing: 8) {
      Button {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guitar.toggleRecordDI()
      } label: {
        HStack(spacing: 5) {
          Circle()
            .fill(guitar.isRecordingDI ? Color.white : LuminousPalette.crimson)
            .frame(width: 7, height: 7)
          Text(
            guitar.isRecordingDI
              ? String(
                format: "%@ %.1fs", L10n.t(.toneAuditionStopRec, language: lang),
                telemetry.recordedDISeconds)
              : L10n.t(.toneAuditionRecord, language: lang)
          )
          .font(.caption.weight(.bold).monospacedDigit())
        }
        .foregroundStyle(guitar.isRecordingDI ? Color.white : LuminousPalette.inkPrimary(scheme))
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background {
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(
              guitar.isRecordingDI
                ? AnyShapeStyle(LuminousPalette.crimsonGradient)
                : AnyShapeStyle(LuminousPalette.pillMuted(scheme)))
        }
      }
      .buttonStyle(.plain)

      let hasRecorded = telemetry.recordedDISeconds >= 0.3
      let playingRec = guitar.auditionMode == .recordedDI
      Button {
        guitar.setAuditionMode(playingRec ? .liveInput : .recordedDI)
      } label: {
        HStack(spacing: 5) {
          Image(systemName: playingRec ? "stop.fill" : "play.fill")
            .font(.caption2.weight(.bold))
          Text(
            hasRecorded
              ? String(
                format: "%@ (%.1fs)", L10n.t(.toneAuditionPlayRec, language: lang),
                telemetry.recordedDISeconds)
              : L10n.t(.toneAuditionPlayRec, language: lang)
          )
          .font(.caption.weight(.bold).monospacedDigit())
        }
        .foregroundStyle(playingRec ? Color.white : LuminousPalette.inkPrimary(scheme))
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background {
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(
              playingRec
                ? AnyShapeStyle(LuminousPalette.playGradient)
                : AnyShapeStyle(LuminousPalette.pillMuted(scheme)))
        }
      }
      .buttonStyle(.plain)
      .disabled(!hasRecorded)
      .opacity(hasRecorded ? 1 : 0.42)

      if hasRecorded {
        Button {
          guitar.clearRecordedDI()
        } label: {
          Image(systemName: "trash")
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.crimson)
            .frame(width: 36, height: 36)
            .background(
              RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(LuminousPalette.pillMuted(scheme)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t(.delete, language: lang))
      }
    }
  }
}

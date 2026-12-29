// Sheets for MiniPlayer's NAM Guitar Tone Studio:
// - TonePresetPickerSheet: Tabbed preset selector separating read-only Built-in factory presets
//   from editable/deletable Custom presets (with Save As, Rename, Delete, and .playtone Import).
// - ToneIOConfigSheet: Audio route readout, Audient iD14 / RØDE AI-1 / Scarlett quick calibration,
//   input channel, buffer frames, dBu calibration, and speaker safety override.
// - ToneAssetPickerSheet: Curated built-in TonePack (with full localized notes),
// downloaded/imported
//   assets, and Files (.nam / .wav) importer.
// - Tone3000BrowserSheet: Keychain Publishable Key setup (with 1-tap Redirect URI copy),
//   OAuth 2.0 PKCE Sign-In, official Select Flow web picker, native REST catalog search/feeds,
//   and explicit per-variant model_url downloads.

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Files Document Picker (.nam / .wav)

struct ToneDocumentPicker: UIViewControllerRepresentable {
  let targetSlot: ToneAssetKind
  let onPicked: (URL) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(onPicked: onPicked)
  }

  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    let types: [UTType]
    if targetSlot == .ir {
      let wav = UTType(filenameExtension: "wav") ?? .audio
      types = [wav, .audio, .data]
    } else {
      // `.nam` has no system UTI on iOS; `.item` ensures `.nam` JSON files are always selectable.
      types = [.item]
    }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.allowsMultipleSelection = false
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context)
  {}

  final class Coordinator: NSObject, UIDocumentPickerDelegate {
    let onPicked: (URL) -> Void

    init(onPicked: @escaping (URL) -> Void) {
      self.onPicked = onPicked
    }

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      guard let url = urls.first else { return }
      onPicked(url)
    }
  }
}

// MARK: - Files Document Picker (.playtone.json / .playarr.json) & Activity Share Sheet

struct PlayToneInterchangePicker: UIViewControllerRepresentable {
  let onPicked: (URL) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(onPicked: onPicked)
  }

  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    var types: [UTType] = [.json, .item]
    if let pt = UTType(filenameExtension: "playtone") { types.insert(pt, at: 0) }
    if let pa = UTType(filenameExtension: "playarr") { types.insert(pa, at: 0) }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.allowsMultipleSelection = false
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context)
  {}

  final class Coordinator: NSObject, UIDocumentPickerDelegate {
    let onPicked: (URL) -> Void

    init(onPicked: @escaping (URL) -> Void) {
      self.onPicked = onPicked
    }

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      guard let url = urls.first else { return }
      onPicked(url)
    }
  }
}

struct ShareFileItem: Identifiable {
  let id = UUID()
  let url: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
  let items: [Any]

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: items, applicationActivities: nil)
  }

  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Audio I/O & Interface Calibration Sheet

struct ToneIOConfigSheet: View {
  @EnvironmentObject var guitar: GuitarRigController
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  private let bufferOptions = [32, 64, 128, 256]

  var body: some View {
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)

        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            routeCard
            interfacePresetsCard
            channelAndBufferCard
            calibrationCard
            speakerSafetyCard
          }
          .padding(16)
        }
        .scrollIndicators(.hidden)
      }
      .navigationTitle(L10n.t(.toneIoSheetTitle, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.t(.done, language: lang)) { dismiss() }
            .fontWeight(.semibold)
        }
      }
      .onAppear {
        guitar.refreshAudioRoute(autoRecognizeInterface: false)
      }
    }
  }

  private var routeCard: some View {
    let r = guitar.routeSummary
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: r.isUSBInterface ? "cable.connector" : "headphones")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(
            r.isUSBInterface ? LuminousPalette.emerald : LuminousPalette.accentText(scheme))
        Text(L10n.t(.toneIoRouteHeader, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        Spacer()
        if r.roundTripLatencyMs > 0.1 {
          Text(String(format: "%.1f ms", r.roundTripLatencyMs))
            .font(.caption.weight(.bold).monospacedDigit())
            .foregroundStyle(LuminousPalette.emerald)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(LuminousPalette.emerald.opacity(0.16)))
        }
      }

      HStack(spacing: 10) {
        routeMetric(
          title: "IN",
          value: r.inputName.isEmpty ? L10n.t(.toneNoInterfaceShort, language: lang) : r.inputName)
        routeMetric(title: "OUT", value: r.outputName)
      }

      HStack(spacing: 12) {
        Text(String(format: "%.1f kHz", r.sampleRateHz / 1000.0))
        Text("·")
        Text("\(r.inputChannelCount) ch IN")
        Text("·")
        Text("\(guitar.ioSettings.bufferFrames) frames")
      }
      .font(.caption2.weight(.semibold).monospacedDigit())
      .foregroundStyle(LuminousPalette.inkMuted(scheme))
    }
    .padding(14)
    .luminousCard(cornerRadius: 20)
  }

  private func routeMetric(title: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
        .foregroundStyle(LuminousPalette.inkMuted(scheme))
      Text(value)
        .font(.caption.weight(.semibold))
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(LuminousPalette.pillMuted(scheme))
    }
  }

  private var interfacePresetsCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(L10n.t(.toneIoInterfacePresets, language: lang))
        .font(.caption.weight(.bold))
        .foregroundStyle(LuminousPalette.inkSecondary(scheme))

      VStack(spacing: 8) {
        ForEach(AudioInterfacePreset.allCases) { preset in
          let active = guitar.ioSettings.interfacePreset == preset
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            guitar.selectInterfacePreset(preset)
          } label: {
            HStack(alignment: .top, spacing: 10) {
              Image(systemName: active ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(
                  active ? LuminousPalette.coral : LuminousPalette.inkMuted(scheme)
                )
                .padding(.top, 1)

              VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                  Text(preset.displayName)
                    .font(.subheadline.weight(active ? .bold : .semibold))
                    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                  Spacer()
                  if preset != .custom {
                    Text(
                      String(
                        format: "Ch %d · +%.1f dBu", preset.defaultChannel + 1, preset.defaultDbu)
                    )
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(
                      active ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme)
                    )
                  }
                }
                Text(preset.hint(in: lang))
                  .font(.caption2)
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            .padding(11)
            .background {
              RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                  active
                    ? LuminousPalette.coral.opacity(scheme == .dark ? 0.18 : 0.12)
                    : LuminousPalette.pillMuted(scheme))
            }
            .overlay {
              RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                  active
                    ? LuminousPalette.coral.opacity(0.42) : LuminousPalette.glassBorder(scheme),
                  lineWidth: 1)
            }
          }
          .buttonStyle(.plain)
        }
      }
    }
    .padding(14)
    .luminousCard(cornerRadius: 20)
  }

  private var channelAndBufferCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 8) {
        Text(L10n.t(.toneIoChannelHeader, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        HStack(spacing: 8) {
          channelButton(index: 0, label: "Ch 1 (D.I.)")
          channelButton(index: 1, label: "Ch 2")
          channelButton(index: 2, label: "Ch 1+2")
        }
      }

      Divider().overlay(LuminousPalette.glassBorder(scheme))

      VStack(alignment: .leading, spacing: 8) {
        Text(L10n.t(.toneIoBufferHeader, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        HStack(spacing: 8) {
          ForEach(bufferOptions, id: \.self) { frames in
            let active = guitar.ioSettings.bufferFrames == frames
            let ms = Double(frames) / 48.0
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              guitar.updateIOSettings { $0.bufferFrames = frames }
            } label: {
              VStack(spacing: 2) {
                Text("\(frames)")
                  .font(.caption.weight(.bold).monospacedDigit())
                Text(String(format: "%.1fms", ms))
                  .font(.system(size: 9.5, weight: .medium, design: .monospaced))
              }
              .foregroundStyle(
                active ? Color.white : LuminousPalette.inkPrimary(scheme)
              )
              .frame(maxWidth: .infinity)
              .padding(.vertical, 8)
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
        }
      }
    }
    .padding(14)
    .luminousCard(cornerRadius: 20)
  }

  private func channelButton(index: Int, label: String) -> some View {
    let active = guitar.ioSettings.inputChannel == index
    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      guitar.updateIOSettings { $0.inputChannel = index }
    } label: {
      Text(label)
        .font(.caption.weight(.bold))
        .foregroundStyle(active ? Color.white : LuminousPalette.inkPrimary(scheme))
        .frame(maxWidth: .infinity)
        .frame(height: 36)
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

  private var calibrationCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(L10n.t(.toneIoDbuHeader, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        Spacer()
        Text(String(format: "+%.1f dBu", guitar.ioSettings.interfaceDbu))
          .font(.caption.weight(.bold).monospacedDigit())
          .foregroundStyle(LuminousPalette.accentText(scheme))
      }

      LuminousGradientSlider(
        value: Double(guitar.ioSettings.interfaceDbu),
        range: 4.0...24.0,
        onChanged: { v in
          let stepped = Float((v * 2.0).rounded() / 2.0)
          guitar.updateIOSettings {
            $0.interfaceDbu = stepped
            $0.interfacePreset = .custom
          }
        },
        onEnded: {}
      )

      HStack {
        Text(L10n.t(.toneInputTrim, language: lang))
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        Spacer()
        Text(String(format: "%+.1f dB", guitar.ioSettings.inputGainDb))
          .font(.caption.weight(.bold).monospacedDigit())
          .foregroundStyle(LuminousPalette.accentText(scheme))
      }

      LuminousGradientSlider(
        value: Double(guitar.ioSettings.inputGainDb),
        range: -12.0...12.0,
        onChanged: { v in
          guitar.updateIOSettings { $0.inputGainDb = Float((v * 2.0).rounded() / 2.0) }
        },
        onEnded: {}
      )

      Divider().overlay(LuminousPalette.glassBorder(scheme))

      Button {
        guitar.updateIOSettings { $0.calibrateToModel.toggle() }
      } label: {
        HStack(spacing: 10) {
          Text(L10n.t(.toneIoCalibrateNamToggle, language: lang))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          Spacer()
          LuminousTogglePill(isOn: guitar.ioSettings.calibrateToModel)
        }
      }
      .buttonStyle(.plain)
    }
    .padding(14)
    .luminousCard(cornerRadius: 20)
  }

  private var speakerSafetyCard: some View {
    Button {
      guitar.updateIOSettings { $0.allowSpeakerOverride.toggle() }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(LuminousPalette.gold)
        VStack(alignment: .leading, spacing: 2) {
          Text(L10n.t(.toneIoSpeakerOverride, language: lang))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          Text(L10n.t(.toneFeedbackGuardMessage, language: lang))
            .font(.caption2)
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer()
        LuminousTogglePill(isOn: guitar.ioSettings.allowSpeakerOverride)
      }
      .padding(14)
      .luminousCard(cornerRadius: 20)
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Tone Asset Picker Sheet (Built-in TonePack + Imported/TONE3000)

struct ToneAssetPickerSheet: View {
  @EnvironmentObject var guitar: GuitarRigController
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  let slot: ToneAssetKind
  let onOpenTone3000: () -> Void
  @State private var searchText = ""
  @State private var showFileImporter = false

  private var sheetTitle: String {
    switch slot {
    case .amp, .fullRig: return L10n.t(.toneAssetPickerAmpTitle, language: lang)
    case .pedal: return L10n.t(.toneAssetPickerPedalTitle, language: lang)
    case .ir: return L10n.t(.toneAssetPickerIrTitle, language: lang)
    }
  }

  private var selectedID: String? {
    switch slot {
    case .amp, .fullRig: return guitar.editingPreset.ampNamAssetID
    case .pedal: return guitar.editingPreset.pedalNamAssetID
    case .ir: return guitar.editingPreset.cabIrAssetID
    }
  }

  private var builtInFamilies: [ToneAssetFamily] {
    let raw: [ToneAssetDescriptor]
    switch slot {
    case .amp, .fullRig: raw = TonePackCatalog.builtInAmps
    case .pedal: raw = TonePackCatalog.builtInPedals
    case .ir: raw = TonePackCatalog.builtInIRs
    }
    return filterFamilies(ToneAssetFamily.group(raw))
  }

  private var customFamilies: [ToneAssetFamily] {
    let raw = guitar.customAssets.filter { asset in
      switch slot {
      case .amp, .fullRig: return asset.kind == .amp || asset.kind == .fullRig
      case .pedal: return asset.kind == .pedal
      case .ir: return asset.kind == .ir
      }
    }
    return filterFamilies(ToneAssetFamily.group(raw))
  }

  private func filterFamilies(_ families: [ToneAssetFamily]) -> [ToneAssetFamily] {
    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return families }
    return families.filter { fam in
      fam.name.lowercased().contains(q)
        || fam.author.lowercased().contains(q)
        || fam.stages.contains { a in
          a.name.lowercased().contains(q)
            || a.displayStageLabel.lowercased().contains(q)
            || a.summary(in: lang).lowercased().contains(q)
            || a.tags.contains { $0.lowercased().contains(q) }
        }
    }
  }

  var body: some View {
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)

        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            searchAndQuickActions

            if !customFamilies.isEmpty {
              sectionHeader(L10n.t(.toneAssetSectionCustom, language: lang))
              VStack(spacing: 8) {
                ForEach(customFamilies) { family in
                  familyCard(family, deletable: true)
                }
              }
            }

            sectionHeader(L10n.t(.toneAssetSectionBuiltIn, language: lang))
            VStack(spacing: 8) {
              ForEach(builtInFamilies) { family in
                familyCard(family, deletable: false)
              }
            }
          }
          .padding(16)
        }
        .scrollIndicators(.hidden)
      }
      .navigationTitle(sheetTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.t(.close, language: lang)) { dismiss() }
            .fontWeight(.semibold)
        }
      }
      .sheet(isPresented: $showFileImporter) {
        ToneDocumentPicker(targetSlot: slot) { url in
          guitar.importLocalFile(url: url, targetSlot: slot)
          dismiss()
        }
      }
    }
  }

  private var searchAndQuickActions: some View {
    VStack(spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .font(.caption.weight(.semibold))
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
        TextField(L10n.t(.tone3000SearchPlaceholder, language: lang), text: $searchText)
          .font(.subheadline)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 12)
      .frame(height: 40)
      .luminousCard(cornerRadius: 14)

      HStack(spacing: 8) {
        Button {
          onOpenTone3000()
          dismiss()
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "globe")
              .font(.caption.weight(.bold))
            Text(L10n.t(.toneOpenTone3000, language: lang))
              .font(.caption.weight(.bold))
          }
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .frame(height: 38)
          .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(
              LuminousPalette.playGradient))
        }
        .buttonStyle(.plain)

        Button {
          showFileImporter = true
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "folder.badge.plus")
              .font(.caption.weight(.bold))
            Text(L10n.t(.toneImportLocalFile, language: lang))
              .font(.caption.weight(.bold))
          }
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .frame(maxWidth: .infinity)
          .frame(height: 38)
          .luminousCard(cornerRadius: 12)
        }
        .buttonStyle(.plain)
      }
    }
  }

  private func sectionHeader(_ text: String) -> some View {
    Text(text)
      .font(.caption.weight(.bold))
      .foregroundStyle(LuminousPalette.inkSecondary(scheme))
      .padding(.horizontal, 4)
  }

  private func familyCard(_ family: ToneAssetFamily, deletable: Bool) -> some View {
    let selectedStage = family.stages.first { $0.id == selectedID }
    let active = selectedStage != nil
    let displayAsset = selectedStage ?? family.representative
    let summary = displayAsset.summary(in: lang)
    let archBadge: String = {
      if displayAsset.kind == .fullRig { return "Full Rig" }
      if family.stages.contains(where: { $0.architecture == "NAM A2" }) { return "NAM A2" }
      return displayAsset.architecture
    }()
    let allTags: [String] = {
      var seen = Set<String>()
      var list: [String] = []
      for s in family.stages {
        for t in s.tags where seen.insert(t).inserted {
          list.append(t)
          if list.count >= 4 { return list }
        }
      }
      return list
    }()

    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          guitar.selectStage(
            displayAsset, inSlot: (slot == .amp || slot == .fullRig) ? displayAsset.kind : slot)
          dismiss()
        } label: {
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
              ZStack(alignment: .bottomTrailing) {
                ToneAssetArtworkView(
                  asset: displayAsset,
                  localImageURL: guitar.assetImageURL(for: displayAsset),
                  size: 44)
                if active {
                  Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LuminousPalette.coral)
                    .background(Circle().fill(Color.white).padding(1))
                    .offset(x: 3, y: 3)
                }
              }

              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  Text(family.name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(
                      active
                        ? LuminousPalette.accentText(scheme) : LuminousPalette.inkPrimary(scheme)
                    )
                    .lineLimit(1)
                  if family.isMultiStage {
                    Text(L10n.f(.toneFamilyStageCount, language: lang, family.stages.count))
                      .font(.system(size: 9.5, weight: .bold))
                      .foregroundStyle(LuminousPalette.accentText(scheme))
                      .padding(.horizontal, 6)
                      .padding(.vertical, 2)
                      .background(
                        Capsule().fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14))
                      )
                  }
                }
                Text(family.author)
                  .font(.caption2)
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
                  .lineLimit(1)
              }
              Spacer()

              Text(archBadge)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(LuminousPalette.inkSecondary(scheme))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(LuminousPalette.pillMuted(scheme)))
            }

            if !summary.isEmpty {
              Text(summary)
                .font(.caption)
                .foregroundStyle(LuminousPalette.inkSecondary(scheme))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
            }

            if !allTags.isEmpty {
              HStack(spacing: 5) {
                ForEach(allTags, id: \.self) { tag in
                  Text(tag)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(LuminousPalette.inkMuted(scheme))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(LuminousPalette.pillMuted(scheme)))
                }
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if deletable {
          Button {
            for st in family.stages {
              guitar.removeCustomAsset(id: st.id)
            }
          } label: {
            Image(systemName: "trash")
              .font(.caption.weight(.semibold))
              .foregroundStyle(LuminousPalette.crimson)
              .frame(width: 28, height: 28)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.t(.delete, language: lang))
          .padding(.top, 8)
        }
      }

      // Inline clickable stage selector strip for multi-stage Gear Families
      if family.isMultiStage {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(family.stages) { stage in
              let isStageActive = stage.id == selectedID
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                guitar.selectStage(
                  stage, inSlot: (slot == .amp || slot == .fullRig) ? stage.kind : slot)
                dismiss()
              } label: {
                Text(stage.displayStageLabel)
                  .font(.system(size: 11, weight: isStageActive ? .bold : .semibold))
                  .foregroundStyle(
                    isStageActive ? Color.white : LuminousPalette.inkPrimary(scheme)
                  )
                  .padding(.horizontal, 10)
                  .padding(.vertical, 5)
                  .background {
                    Capsule().fill(
                      isStageActive
                        ? AnyShapeStyle(LuminousPalette.playGradient)
                        : AnyShapeStyle(LuminousPalette.pillMuted(scheme)))
                  }
                  .overlay {
                    Capsule().strokeBorder(
                      isStageActive
                        ? Color.white.opacity(0.28) : LuminousPalette.glassBorder(scheme),
                      lineWidth: 0.75)
                  }
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }
    .padding(12)
    .background {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(
          active
            ? LuminousPalette.coral.opacity(scheme == .dark ? 0.16 : 0.10)
            : LuminousPalette.glassFill(scheme))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(
          active ? LuminousPalette.coral.opacity(0.45) : LuminousPalette.glassBorder(scheme),
          lineWidth: 1)
    }
  }
}

// MARK: - TONE3000 OAuth PKCE & Catalog Browser Sheet

struct Tone3000BrowserSheet: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var guitar: GuitarRigController
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  let preferredSlot: ToneAssetKind?

  @State private var keyInput = ""
  @State private var showKeySetup = false
  @State private var copiedRedirect = false
  @State private var query = ""
  @State private var feed: Tone3000Feed = .trending
  @State private var gear: Tone3000GearFilter = .all

  @State private var expandedToneID: String?
  @State private var variantsByToneID: [String: [Tone3000ModelVariant]] = [:]
  @State private var loadingVariantsToneID: String?
  @State private var downloadingVariantID: String?
  @State private var downloadingPackToneID: String?
  @State private var packProgress: (done: Int, total: Int) = (0, 0)
  @State private var selectedWebTone: Tone3000ToneSummary?
  @State private var feedTask: Task<Void, Never>?
  @State private var activeDownloadTask: Task<Void, Never>?

  private static let curatedQuickSearches:
    [(label: String, query: String, gear: Tone3000GearFilter)] = [
      ("JCM900", "JCM900", .amp),
      ("Two-Rock", "Two-Rock", .amp),
      ("Vibroverb", "Vibroverb", .fullRig),
      ("Dumble SSS", "Steel String Singer", .amp),
      ("Super Reverb", "Super Reverb", .amp),
      ("1959 Plexi", "1959 Plexi", .amp),
      ("Boss BD-2", "Boss BD-2", .pedal),
      ("Fuzz Face", "Fuzz Face", .pedal),
      ("ProCo RAT", "ProCo RAT", .pedal),
      ("Klon", "Klon", .pedal),
    ]

  var body: some View {
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)

        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            if guitar.tone3000PublishableKey.isEmpty || showKeySetup {
              keySetupCard
            }

            if !guitar.tone3000PublishableKey.isEmpty {
              authAndActionsCard
            }

            if let err = guitar.tone3000Error {
              HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(LuminousPalette.crimson)
                Text(err)
                  .font(.caption)
                  .foregroundStyle(LuminousPalette.crimson)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .padding(12)
              .frame(maxWidth: .infinity, alignment: .leading)
              .luminousCard(cornerRadius: 14)
            }

            if let picked = selectedWebTone {
              toneRow(picked, isHighlighted: true)
            }

            if guitar.tone3000SignedIn {
              searchAndFilterBar

              if guitar.tone3000Loading && guitar.tone3000Results.isEmpty {
                HStack {
                  Spacer()
                  ProgressView().tint(LuminousPalette.coral)
                  Spacer()
                }
                .padding(.vertical, 32)
              } else {
                LazyVStack(spacing: 10) {
                  ForEach(guitar.tone3000Results) { tone in
                    toneRow(tone, isHighlighted: false)
                  }
                }
              }
            }
          }
          .padding(16)
        }
        .scrollIndicators(.hidden)
      }
      .navigationTitle(L10n.t(.tone3000Title, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          if !guitar.tone3000PublishableKey.isEmpty {
            Button {
              showKeySetup.toggle()
            } label: {
              Image(systemName: "key.fill")
                .font(.subheadline.weight(.semibold))
            }
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.t(.close, language: lang)) { dismiss() }
            .fontWeight(.semibold)
        }
      }
      .onAppear {
        keyInput = guitar.tone3000PublishableKey
        if let preferredSlot {
          switch preferredSlot {
          case .amp: gear = .amp
          case .fullRig: gear = .fullRig
          case .pedal: gear = .pedal
          case .ir: gear = .ir
          }
        }
        if guitar.tone3000SignedIn && guitar.tone3000Results.isEmpty {
          Task { await reloadFeed() }
        }
      }
      .onChange(of: guitar.tone3000SignedIn) { _, signedIn in
        if signedIn {
          Task { await reloadFeed() }
        } else {
          feedTask?.cancel()
          feedTask = nil
          selectedWebTone = nil
          expandedToneID = nil
        }
      }
      .onDisappear {
        feedTask?.cancel()
        activeDownloadTask?.cancel()
      }
    }
  }

  private var keySetupCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "key.fill")
          .foregroundStyle(LuminousPalette.accentText(scheme))
        Text(L10n.t(.tone3000SetupTitle, language: lang))
          .font(.subheadline.weight(.bold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
      }

      Text(L10n.t(.tone3000SetupSubtitle, language: lang))
        .font(.caption)
        .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        .fixedSize(horizontal: false, vertical: true)

      HStack(spacing: 8) {
        Text(Tone3000Client.redirectURI)
          .font(.system(size: 11, weight: .semibold, design: .monospaced))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .lineLimit(1)
          .minimumScaleFactor(0.75)
        Spacer()
        Button {
          UIPasteboard.general.string = Tone3000Client.redirectURI
          copiedRedirect = true
          DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { copiedRedirect = false }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: copiedRedirect ? "checkmark" : "doc.on.doc")
            Text(
              copiedRedirect
                ? L10n.t(.done, language: lang) : L10n.t(.tone3000CopyRedirect, language: lang))
          }
          .font(.caption2.weight(.bold))
          .foregroundStyle(LuminousPalette.accentText(scheme))
          .padding(.horizontal, 9)
          .padding(.vertical, 5)
          .background(Capsule().fill(LuminousPalette.coral.opacity(0.16)))
        }
        .buttonStyle(.plain)
      }
      .padding(10)
      .background {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(LuminousPalette.pillMuted(scheme))
      }

      HStack(spacing: 8) {
        TextField(L10n.t(.tone3000KeyPlaceholder, language: lang), text: $keyInput)
          .font(.system(size: 12.5, design: .monospaced))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .padding(.horizontal, 12)
          .frame(height: 40)
          .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .fill(LuminousPalette.pillMuted(scheme))
          }

        Button {
          guitar.saveTone3000PublishableKey(keyInput)
          showKeySetup = false
        } label: {
          Text(L10n.t(.save, language: lang))
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LuminousPalette.playGradient)
                .opacity(
                  keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(14)
    .luminousCard(cornerRadius: 20)
  }

  private var authAndActionsCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Circle()
          .fill(
            guitar.tone3000SignedIn ? LuminousPalette.emerald : LuminousPalette.inkMuted(scheme)
          )
          .frame(width: 8, height: 8)
        Text(
          guitar.tone3000SignedIn
            ? L10n.t(.tone3000Connected, language: lang)
            : L10n.t(.tone3000SignIn, language: lang)
        )
        .font(.subheadline.weight(.bold))
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        Spacer()
        if guitar.tone3000SignedIn {
          Button(L10n.t(.tone3000SignOut, language: lang)) {
            feedTask?.cancel()
            feedTask = nil
            selectedWebTone = nil
            expandedToneID = nil
            variantsByToneID.removeAll()
            guitar.signOutTone3000()
          }
          .font(.caption.weight(.semibold))
          .foregroundStyle(LuminousPalette.crimson)
          .buttonStyle(.plain)
        }
      }

      HStack(spacing: 8) {
        if !guitar.tone3000SignedIn {
          Button {
            guitar.startTone3000OAuth(selectToneFlow: false) { _ in
              Task { await reloadFeed() }
            }
          } label: {
            Text(L10n.t(.tone3000SignIn, language: lang))
              .font(.caption.weight(.bold))
              .foregroundStyle(.white)
              .frame(maxWidth: .infinity)
              .frame(height: 40)
              .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                  .fill(LuminousPalette.playGradient))
          }
          .buttonStyle(.plain)
        }

        Button {
          let fmt = (preferredSlot == .ir) ? "ir" : "nam"
          guitar.startTone3000OAuth(selectToneFlow: true, format: fmt) { toneID in
            Task { await handleWebSelectedTone(id: toneID) }
          }
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "safari")
              .font(.caption.weight(.bold))
            Text(L10n.t(.tone3000WebPicker, language: lang))
              .font(.caption.weight(.bold))
          }
          .foregroundStyle(
            guitar.tone3000SignedIn ? Color.white : LuminousPalette.accentText(scheme)
          )
          .frame(maxWidth: .infinity)
          .frame(height: 40)
          .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .fill(
                guitar.tone3000SignedIn
                  ? AnyShapeStyle(LuminousPalette.playGradient)
                  : AnyShapeStyle(LuminousPalette.coral.opacity(0.16)))
          }
        }
        .buttonStyle(.plain)
      }
    }
    .padding(14)
    .luminousCard(cornerRadius: 20)
  }

  private var searchAndFilterBar: some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .font(.caption.weight(.semibold))
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
        TextField(L10n.t(.tone3000SearchPlaceholder, language: lang), text: $query)
          .font(.subheadline)
          .submitLabel(.search)
          .onSubmit { Task { await reloadFeed() } }
        if !query.isEmpty {
          Button {
            query = ""
            Task { await reloadFeed() }
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 12)
      .frame(height: 40)
      .luminousCard(cornerRadius: 14)

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          feedPill(.trending, title: L10n.t(.tone3000FeedTrending, language: lang))
          feedPill(.latest, title: L10n.t(.tone3000FeedLatest, language: lang))
          feedPill(.favorited, title: L10n.t(.tone3000FeedFavorites, language: lang))
          feedPill(.downloaded, title: L10n.t(.tone3000FeedDownloaded, language: lang))
        }
      }

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          gearPill(.all, title: L10n.t(.toneFilterAll, language: lang))
          gearPill(.amp, title: L10n.t(.toneFilterAmp, language: lang))
          gearPill(.fullRig, title: L10n.t(.toneFilterFullRig, language: lang))
          gearPill(.pedal, title: L10n.t(.toneFilterPedal, language: lang))
          gearPill(.ir, title: L10n.t(.toneFilterIR, language: lang))
        }
      }

      // Curated Bocchi the Rock! & John Mayer quick-search chips
      VStack(alignment: .leading, spacing: 5) {
        Text(L10n.t(.tone3000QuickSearchHeader, language: lang))
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .padding(.horizontal, 2)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(Self.curatedQuickSearches, id: \.label) { chip in
              let isHit = query.lowercased() == chip.query.lowercased()
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                query = chip.query
                gear = chip.gear
                Task { await reloadFeed() }
              } label: {
                HStack(spacing: 4) {
                  Image(systemName: "sparkles")
                    .font(.system(size: 9, weight: .bold))
                  Text(chip.label)
                    .font(.caption2.weight(.bold))
                }
                .foregroundStyle(
                  isHit ? Color.white : LuminousPalette.accentText(scheme)
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background {
                  Capsule().fill(
                    isHit
                      ? AnyShapeStyle(LuminousPalette.playGradient)
                      : AnyShapeStyle(
                        LuminousPalette.coral.opacity(scheme == .dark ? 0.18 : 0.11)))
                }
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }
  }

  private func feedPill(_ f: Tone3000Feed, title: String) -> some View {
    let active = feed == f && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return Button {
      feed = f
      query = ""
      Task { await reloadFeed() }
    } label: {
      PillLabel(text: title, active: active)
    }
    .buttonStyle(.plain)
  }

  private func gearPill(_ g: Tone3000GearFilter, title: String) -> some View {
    let active = gear == g
    return Button {
      gear = g
      Task { await reloadFeed() }
    } label: {
      Text(title)
        .font(.caption2.weight(.bold))
        .foregroundStyle(
          active ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme)
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
          Capsule()
            .fill(active ? LuminousPalette.coral.opacity(0.18) : LuminousPalette.pillMuted(scheme))
        }
    }
    .buttonStyle(.plain)
  }

  private func toneRow(_ tone: Tone3000ToneSummary, isHighlighted: Bool) -> some View {
    let expanded = expandedToneID == tone.id
    return VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
          if expanded {
            expandedToneID = nil
          } else {
            expandedToneID = tone.id
            Task { await loadVariantsIfNeeded(toneID: tone.id) }
          }
        }
      } label: {
        HStack(alignment: .top, spacing: 10) {
          ToneAssetArtworkView(
            asset: ToneAssetDescriptor(
              id: "t3k.preview.\(tone.id)",
              name: tone.title,
              author: tone.creator,
              kind: tone.inferredKind,
              architecture: tone.isIR ? "IR WAV" : "NAM",
              source: .imported(fileName: "")
            ),
            localImageURL: nil,
            remoteImageURL: tone.primaryImageURL,
            size: 56)

          VStack(alignment: .leading, spacing: 3) {
            Text(tone.title)
              .font(.subheadline.weight(.bold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .multilineTextAlignment(.leading)
            HStack(spacing: 6) {
              Text(tone.creator)
              Text("·")
              Text(tone.gear.uppercased())
              if tone.downloadsCount > 0 {
                Text("·")
                Text("\(tone.downloadsCount) ↓")
              }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(LuminousPalette.inkMuted(scheme))

            if !tone.description.isEmpty {
              Text(tone.description)
                .font(.caption2)
                .foregroundStyle(LuminousPalette.inkSecondary(scheme))
                .lineLimit(expanded ? 5 : 2)
            }
          }
          Spacer()
          Image(systemName: expanded ? "chevron.up" : "chevron.down")
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .padding(.top, 4)
        }
      }
      .buttonStyle(.plain)

      if expanded {
        let httpsImages = tone.images.compactMap { URL(string: $0) }.filter {
          Tone3000Client.isAllowedHttpsURL($0)
        }
        if !httpsImages.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              ForEach(httpsImages, id: \.absoluteString) { imgURL in
                AsyncImage(url: imgURL) { phase in
                  switch phase {
                  case .success(let img):
                    img.resizable().scaledToFill()
                  case .failure:
                    Rectangle()
                      .fill(LuminousPalette.pillMuted(scheme))
                      .overlay {
                        Image(systemName: "photo")
                          .font(.title3)
                          .foregroundStyle(LuminousPalette.inkMuted(scheme))
                      }
                  case .empty:
                    Rectangle()
                      .fill(LuminousPalette.pillMuted(scheme))
                      .overlay { ProgressView().controlSize(.small).tint(LuminousPalette.coral) }
                  @unknown default:
                    Rectangle().fill(LuminousPalette.pillMuted(scheme))
                  }
                }
                .frame(width: httpsImages.count == 1 ? 260 : 180, height: 132)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                  RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 0.75)
                }
              }
            }
          }
        }

        Divider().overlay(LuminousPalette.glassBorder(scheme))
        if loadingVariantsToneID == tone.id {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(LuminousPalette.coral)
            Text(L10n.t(.fileDetailsLoading, language: lang))
              .font(.caption)
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
        } else if let variants = variantsByToneID[tone.id], !variants.isEmpty {
          VStack(spacing: 6) {
            if variants.count >= 2 {
              let packCount = min(variants.count, 6)
              let isPackBusy = downloadingPackToneID == tone.id
              Button {
                startDownloadPack(tone: tone, variants: variants)
              } label: {
                HStack(spacing: 6) {
                  if isPackBusy {
                    ProgressView().controlSize(.mini).tint(.white)
                    Text(
                      L10n.f(
                        .tone3000DownloadingPackProgress, language: lang,
                        packProgress.done, packProgress.total))
                  } else {
                    Image(systemName: "square.stack.3d.down.right.fill")
                      .font(.caption.weight(.bold))
                    Text(L10n.f(.tone3000DownloadPack, language: lang, packCount))
                  }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                  RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LuminousPalette.playGradient))
              }
              .buttonStyle(.plain)
              .disabled(downloadingVariantID != nil || downloadingPackToneID != nil)
            }

            ForEach(variants) { v in
              let isBusy = downloadingVariantID == v.id
              HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                  Text(v.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                    .lineLimit(1)
                  Text("\(v.sizeLabel) · \(v.architecture)")
                    .font(.caption2)
                    .foregroundStyle(LuminousPalette.inkMuted(scheme))
                }
                Spacer()
                Button {
                  startDownloadVariant(tone: tone, variant: v)
                } label: {
                  HStack(spacing: 4) {
                    if isBusy {
                      ProgressView().controlSize(.mini).tint(.white)
                    } else {
                      Image(systemName: "arrow.down.circle.fill")
                        .font(.caption.weight(.bold))
                    }
                    Text(
                      L10n.t(isBusy ? .tone3000Downloading : .tone3000LoadVariant, language: lang))
                  }
                  .font(.caption2.weight(.bold))
                  .foregroundStyle(.white)
                  .padding(.horizontal, 11)
                  .padding(.vertical, 6)
                  .background(Capsule().fill(LuminousPalette.playGradient))
                }
                .buttonStyle(.plain)
                .disabled(downloadingVariantID != nil || downloadingPackToneID != nil)
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 7)
              .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                  .fill(LuminousPalette.pillMuted(scheme))
              }
            }
          }
        }
      }
    }
    .padding(12)
    .background {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(
          isHighlighted
            ? LuminousPalette.coral.opacity(scheme == .dark ? 0.16 : 0.10)
            : LuminousPalette.glassFill(scheme))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(
          isHighlighted ? LuminousPalette.coral.opacity(0.45) : LuminousPalette.glassBorder(scheme),
          lineWidth: 1)
    }
  }

  private func reloadFeed() async {
    feedTask?.cancel()
    let curFeed = feed
    let curQuery = query
    let curGear = gear
    let task = Task {
      guard !Task.isCancelled else { return }
      await guitar.fetchTone3000Catalog(feed: curFeed, query: curQuery, gear: curGear)
    }
    feedTask = task
    await task.value
  }

  private func loadVariantsIfNeeded(toneID: String) async {
    guard variantsByToneID[toneID] == nil else { return }
    loadingVariantsToneID = toneID
    defer { loadingVariantsToneID = nil }
    do {
      let list = try await guitar.fetchTone3000Models(toneID: toneID)
      variantsByToneID[toneID] = list
    } catch is CancellationError {
      return
    } catch {
      guitar.tone3000Error = error.localizedDescription
    }
  }

  private func handleWebSelectedTone(id: String) async {
    do {
      let detail = try await guitar.fetchTone3000Detail(toneID: id)
      selectedWebTone = detail
      expandedToneID = detail.id
      await loadVariantsIfNeeded(toneID: detail.id)
    } catch is CancellationError {
      return
    } catch {
      guitar.tone3000Error = error.localizedDescription
    }
  }

  private func startDownloadVariant(tone: Tone3000ToneSummary, variant: Tone3000ModelVariant) {
    guard downloadingVariantID == nil, downloadingPackToneID == nil else { return }
    downloadingVariantID = variant.id
    activeDownloadTask = Task {
      defer {
        downloadingVariantID = nil
        activeDownloadTask = nil
      }
      do {
        let asset = try await guitar.downloadAndApplyTone3000Variant(
          tone: tone, variant: variant, preferredSlot: preferredSlot)
        guard !Task.isCancelled else { return }
        model.banner = asset.name
        dismiss()
      } catch is CancellationError {
        return
      } catch {
        guitar.tone3000Error = error.localizedDescription
      }
    }
  }

  private func startDownloadPack(tone: Tone3000ToneSummary, variants: [Tone3000ModelVariant]) {
    guard downloadingVariantID == nil, downloadingPackToneID == nil else { return }
    downloadingPackToneID = tone.id
    packProgress = (0, min(variants.count, 6))
    activeDownloadTask = Task {
      defer {
        downloadingPackToneID = nil
        activeDownloadTask = nil
      }
      do {
        let saved = try await guitar.downloadAndApplyTone3000Pack(
          tone: tone, variants: variants, preferredSlot: preferredSlot
        ) { done, total in
          packProgress = (done, total)
        }
        guard !Task.isCancelled, !saved.isEmpty else { return }
        model.banner = L10n.f(.tone3000PackLoadedBanner, language: lang, tone.title, saved.count)
        dismiss()
      } catch is CancellationError {
        return
      } catch {
        guitar.tone3000Error = error.localizedDescription
      }
    }
  }
}

// MARK: - Tabbed Preset Picker Sheet (Built-in Read-Only vs Custom Editable)

struct TonePresetPickerSheet: View {
  enum PresetTab: String, CaseIterable {
    case builtIn
    case custom
  }

  @EnvironmentObject var model: AppModel
  @EnvironmentObject var guitar: GuitarRigController
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  @StateObject private var sheetModals = LuminousModalPresenter()
  @State private var selectedTab: PresetTab
  @State private var showInterchangeImporter = false
  private let selectedPresetID: UUID?
  private let onSelectPreset: ((TonePreset) -> Void)?

  init(
    initialIsCustom: Bool = false,
    selectedPresetID: UUID? = nil,
    onSelectPreset: ((TonePreset) -> Void)? = nil
  ) {
    _selectedTab = State(initialValue: initialIsCustom ? .custom : .builtIn)
    self.selectedPresetID = selectedPresetID
    self.onSelectPreset = onSelectPreset
  }

  var body: some View {
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)

        VStack(spacing: 12) {
          tabSelectorBar
            .padding(.horizontal, 16)
            .padding(.top, 10)

          ScrollView {
            VStack(alignment: .leading, spacing: 10) {
              if selectedTab == .builtIn {
                builtInTabContent
              } else {
                customTabContent
              }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
          }
          .scrollIndicators(.hidden)
        }
      }
      .navigationTitle(L10n.t(.tonePresetPickerTitle, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.t(.close, language: lang)) { dismiss() }
            .fontWeight(.semibold)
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
              selectedTab = .custom
            }
          }
        }
      }
    }
    .luminousModalHost(sheetModals)
  }

  private var tabSelectorBar: some View {
    HStack(spacing: 6) {
      tabButton(
        tab: .builtIn,
        title: L10n.t(.tonePresetTabBuiltIn, language: lang),
        count: guitar.builtInPresets.count,
        icon: "lock.fill"
      )
      tabButton(
        tab: .custom,
        title: L10n.t(.tonePresetTabCustom, language: lang),
        count: guitar.customPresets.count,
        icon: "slider.horizontal.3"
      )
    }
    .padding(4)
    .luminousCard(cornerRadius: 16)
  }

  private func tabButton(tab: PresetTab, title: String, count: Int, icon: String) -> some View {
    let active = selectedTab == tab
    return Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
        selectedTab = tab
      }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: icon)
          .font(.system(size: 10.5, weight: .bold))
        Text(title)
          .font(.caption.weight(.bold))
        Text("\(count)")
          .font(.system(size: 10, weight: .bold, design: .monospaced))
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background {
            Capsule().fill(
              active
                ? Color.white.opacity(0.24)
                : LuminousPalette.glassBorder(scheme).opacity(0.75))
          }
      }
      .foregroundStyle(active ? Color.white : LuminousPalette.inkPrimary(scheme))
      .frame(maxWidth: .infinity)
      .frame(height: 36)
      .background {
        if active {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(LuminousPalette.playGradient)
        }
      }
    }
    .buttonStyle(.plain)
  }

  // MARK: - Built-In Tab (Read-Only, Save As Only)

  @ViewBuilder
  private var builtInTabContent: some View {
    HStack(spacing: 8) {
      Image(systemName: "lock.shield.fill")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(LuminousPalette.accentText(scheme))
      Text(L10n.t(.tonePresetPickerBuiltInNotice, language: lang))
        .font(.caption2.weight(.medium))
        .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      RoundedRectangle(cornerRadius: 13, style: .continuous)
        .fill(LuminousPalette.pillMuted(scheme))
    }

    ForEach(guitar.builtInPresets) { preset in
      presetCard(preset)
    }
  }

  // MARK: - Custom Tab (Editable, Renameable, Deletable)

  @ViewBuilder
  private var customTabContent: some View {
    HStack(spacing: 8) {
      Button {
        presentSaveAsModal(for: guitar.editingPreset)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "doc.on.doc")
            .font(.caption.weight(.bold))
          Text(L10n.t(.tonePresetSaveCurrentAsCustom, language: lang))
            .font(.caption.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.82)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(
          RoundedRectangle(cornerRadius: 12, style: .continuous).fill(
            LuminousPalette.playGradient))
      }
      .buttonStyle(.plain)

      Button {
        showInterchangeImporter = true
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "square.and.arrow.down")
            .font(.caption.weight(.bold))
          Text(L10n.t(.toneImportLocalFile, language: lang))
            .font(.caption.weight(.bold))
            .lineLimit(1)
        }
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        .padding(.horizontal, 13)
        .frame(height: 38)
        .luminousCard(cornerRadius: 12)
      }
      .buttonStyle(.plain)
    }

    if guitar.customPresets.isEmpty {
      VStack(spacing: 10) {
        Image(systemName: "slider.horizontal.3")
          .font(.system(size: 28, weight: .semibold))
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
        Text(L10n.t(.tonePresetCustomEmptyTitle, language: lang))
          .font(.subheadline.weight(.bold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        Text(L10n.t(.tonePresetCustomEmptyHint, language: lang))
          .font(.caption)
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 32)
      .frame(maxWidth: .infinity)
      .luminousCard(cornerRadius: 18)
    } else {
      ForEach(guitar.customPresets) { preset in
        presetCard(preset)
      }
    }
  }

  // MARK: - Preset Row Card

  private func presetCard(_ preset: TonePreset) -> some View {
    let active = preset.id == (selectedPresetID ?? guitar.editingPreset.id)
    let desc = preset.description(in: lang)
    let chainSummary = signalChainSummary(for: preset)

    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 8) {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          if let onSelectPreset {
            onSelectPreset(preset)
          } else {
            guitar.selectPreset(id: preset.id)
          }
          dismiss()
        } label: {
          HStack(spacing: 8) {
            Circle()
              .fill(presetDotColor(preset))
              .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 6) {
                Text(preset.name)
                  .font(.subheadline.weight(.bold))
                  .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                  .lineLimit(1)

                if active {
                  Text(L10n.t(.tonePresetActiveBadge, language: lang))
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(LuminousPalette.playGradient))
                }
              }

              if !chainSummary.isEmpty {
                Text(chainSummary)
                  .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
                  .lineLimit(1)
              }
            }

            Spacer(minLength: 4)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        HStack(spacing: 6) {
          // Save As / Duplicate (available for both Built-in and Custom)
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            presentSaveAsModal(for: preset)
          } label: {
            Image(systemName: "doc.on.doc")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .frame(width: 30, height: 30)
              .background(Circle().fill(LuminousPalette.pillMuted(scheme)))
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.t(.tonePresetSaveAs, language: lang))

          if !preset.isBuiltIn {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              presentRenameModal(for: preset)
            } label: {
              Image(systemName: "pencil")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                .frame(width: 30, height: 30)
                .background(Circle().fill(LuminousPalette.pillMuted(scheme)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t(.rename, language: lang))

            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              presentDeleteConfirm(for: preset)
            } label: {
              Image(systemName: "trash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LuminousPalette.crimson)
                .frame(width: 30, height: 30)
                .background(Circle().fill(LuminousPalette.crimson.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t(.delete, language: lang))
          }
        }
      }

      if !desc.isEmpty {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          if let onSelectPreset {
            onSelectPreset(preset)
          } else {
            guitar.selectPreset(id: preset.id)
          }
          dismiss()
        } label: {
          Text(desc)
            .font(.caption)
            .foregroundStyle(LuminousPalette.inkSecondary(scheme))
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(13)
    .background {
      RoundedRectangle(cornerRadius: 17, style: .continuous)
        .fill(
          active
            ? LuminousPalette.coral.opacity(scheme == .dark ? 0.16 : 0.10)
            : LuminousPalette.glassFill(scheme, strong: true))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 17, style: .continuous)
        .strokeBorder(
          active ? LuminousPalette.coral.opacity(0.50) : LuminousPalette.glassBorder(scheme),
          lineWidth: active ? 1.25 : 0.85)
    }
  }

  private func presetDotColor(_ preset: TonePreset) -> Color {
    if !preset.isBuiltIn { return LuminousPalette.violet }
    switch preset.category {
    case .jrock: return LuminousPalette.coral
    case .blues: return LuminousPalette.indigo
    case .clean: return LuminousPalette.emerald
    case .highGain: return LuminousPalette.amber
    case .custom: return LuminousPalette.violet
    }
  }

  private func signalChainSummary(for preset: TonePreset) -> String {
    var parts: [String] = []
    if preset.driveEnabled {
      switch preset.driveMode {
      case .builtInTS808: parts.append("TS808")
      case .builtInBD2: parts.append("BD-2")
      case .builtInRAT: parts.append("RAT")
      case .builtInCleanBoost: parts.append("Boost")
      case .pedalNam:
        if let pedal = guitar.asset(id: preset.pedalNamAssetID) {
          parts.append(pedal.name)
        }
      }
    }
    if preset.ampEnabled, let amp = guitar.asset(id: preset.ampNamAssetID) {
      parts.append(amp.name)
    }
    if preset.cabEnabled, let cab = guitar.asset(id: preset.cabIrAssetID) {
      parts.append(cab.name)
    }
    return parts.joined(separator: " → ")
  }

  // MARK: - Sheet-Hosted Modals

  private func presentSaveAsModal(for preset: TonePreset) {
    let source = (preset.id == guitar.editingPreset.id) ? guitar.editingPreset : preset
    sheetModals.presentInput(
      LuminousInputConfig(
        title: L10n.t(.tonePresetSaveAs, language: lang),
        placeholder: L10n.t(.tonePresetSaveAsPlaceholder, language: lang),
        initialText: source.name + " Custom",
        confirmTitle: L10n.t(.save, language: lang)
      ) { name, _ in
        let created = guitar.duplicatePreset(source, newName: name)
        model.banner = L10n.f(.tonePresetSavedBanner, language: lang, created.name)
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
          selectedTab = .custom
        }
      })
  }

  private func presentRenameModal(for preset: TonePreset) {
    guard !preset.isBuiltIn else { return }
    sheetModals.presentInput(
      LuminousInputConfig(
        title: L10n.t(.rename, language: lang),
        placeholder: L10n.t(.tonePresetSaveAsPlaceholder, language: lang),
        initialText: preset.name,
        confirmTitle: L10n.t(.save, language: lang)
      ) { name, _ in
        _ = guitar.renamePreset(id: preset.id, to: name)
      })
  }

  private func presentDeleteConfirm(for preset: TonePreset) {
    guard !preset.isBuiltIn else { return }
    sheetModals.presentConfirm(
      LuminousConfirmConfig(
        title: L10n.f(.tonePresetDeleteConfirmTitle, language: lang, preset.name),
        message: L10n.t(.tonePresetDeleteConfirmMsg, language: lang),
        confirmTitle: L10n.t(.delete, language: lang),
        isDestructive: true
      ) {
        _ = guitar.deletePreset(id: preset.id)
      })
  }
}

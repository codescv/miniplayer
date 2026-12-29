// Root navigation: Concept C Luminous Glass floating frosted-glass 3-tab capsule dock
// (媒体库 / 播放列表 / 音色) with a fused floating glass Mini-Player pill directly above it,
// centralized LuminousModalPresenter (zero system alerts), and floating LuminousToast.

import SwiftUI

enum RootTab: Hashable {
  case library
  case playlists
  case tone
}

extension EnvironmentValues {
  @Entry var appLanguage: ResolvedLanguage = .en
}

public struct RootView: View {
  @StateObject private var model = AppModel()
  @StateObject private var modals = LuminousModalPresenter()
  @StateObject private var swipeCoordinator = SwipeRowCoordinator()
  @Environment(\.scenePhase) private var scenePhase
  @State private var showNowPlaying = false
  @State private var tab: RootTab = .library
  @Namespace private var tabNamespace

  public init() {}

  public var body: some View {
    ZStack {
      // Base content + floating dock/FABs ignore keyboard safe area so the dock and `+` FAB
      // stay anchored at the bottom instead of lifting behind LuminousInputOverlay.
      ZStack(alignment: .bottom) {
        LuminousBackdrop(style: .library)

        ZStack {
          LibraryView()
            .opacity(tab == .library ? 1 : 0)
            .allowsHitTesting(tab == .library)
            .accessibilityHidden(tab != .library)

          PlaylistsView()
            .opacity(tab == .playlists ? 1 : 0)
            .allowsHitTesting(tab == .playlists)
            .accessibilityHidden(tab != .playlists)

          ToneStudioView()
            .opacity(tab == .tone ? 1 : 0)
            .allowsHitTesting(tab == .tone)
            .accessibilityHidden(tab != .tone)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        VStack(spacing: 8) {
          MiniPlayerBar(showNowPlaying: $showNowPlaying)
          LuminousTabDock(
            selection: $tab,
            namespace: tabNamespace,
            guitarLiveActive: model.guitar.liveMonitorEnabled
          ) {
            swipeCoordinator.closeAll()
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
      }
      .ignoresSafeArea(.keyboard, edges: .bottom)

      // Modals respect keyboard safe area so LuminousInputOverlay floats cleanly above the
      // keyboard.
      LuminousModalOverlayStack(presenter: modals)
    }
    .tint(LuminousPalette.coral)
    .environment(\.appLanguage, model.resolvedLanguage)
    .environment(\.locale, Locale(identifier: model.resolvedLanguage.localeIdentifier))
    .environmentObject(model)
    .environmentObject(model.playback)
    .environmentObject(model.guitar)
    .environmentObject(model.studio)
    .environmentObject(modals)
    .environmentObject(swipeCoordinator)
    .overlay(alignment: .top) { LuminousToast(text: $model.banner) }
    .sheet(isPresented: $showNowPlaying) {
      NowPlayingSheetHost(model: model)
        .presentationDragIndicator(.hidden)
    }
    .sheet(isPresented: $model.showSettings) {
      SettingsSheetHost(model: model)
    }
    .task {
      model.guitar.isMeterUIVisible = (tab == .tone && !showNowPlaying)
      await model.onLaunch()
    }
    .onChange(of: tab) { _, newTab in
      model.guitar.isMeterUIVisible = (newTab == .tone && !showNowPlaying)
    }
    .onChange(of: showNowPlaying) { _, showing in
      model.guitar.isMeterUIVisible = (tab == .tone && !showing)
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { model.flush() }
    }
    .onChange(of: model.playback.expandRequest) { _, _ in
      if model.playback.currentTrack != nil { showNowPlaying = true }
    }
    .onChange(of: model.openToneTabRequest) { _, _ in
      showNowPlaying = false
      withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
        tab = .tone
      }
    }
    .onChange(of: model.playback.errorMessage) { _, msg in
      guard let msg, !showNowPlaying else { return }
      modals.presentNotice(
        title: L10n.t(.playbackNoticeTitle, language: model.resolvedLanguage), message: msg)
      model.playback.errorMessage = nil
    }
    .onOpenURL { url in
      guard url.isFileURL else { return }
      let lower = url.lastPathComponent.lowercased()
      guard
        lower.hasSuffix(".playtone") || lower.hasSuffix(".playtone.json")
          || lower.hasSuffix(".playarr") || lower.hasSuffix(".playarr.json")
      else { return }
      Task {
        if let res = await model.guitar.importInterchangeFile(
          url: url, tracks: model.tracks, targetTrackID: nil, forceTargetTrack: false,
          language: model.resolvedLanguage)
        {
          model.banner = res.banner
          if res.importedPresets {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
              tab = .tone
            }
          }
        }
      }
    }
  }
}

/// Hosts `NowPlayingView` with its own `LuminousModalPresenter` so overlays appear above the sheet.
private struct NowPlayingSheetHost: View {
  @ObservedObject var model: AppModel
  @StateObject private var sheetModals = LuminousModalPresenter()
  @StateObject private var sheetSwipe = SwipeRowCoordinator()

  var body: some View {
    NowPlayingView()
      .environment(\.appLanguage, model.resolvedLanguage)
      .environment(\.locale, Locale(identifier: model.resolvedLanguage.localeIdentifier))
      .environmentObject(model)
      .environmentObject(model.playback)
      .environmentObject(model.guitar)
      .environmentObject(model.studio)
      .environmentObject(sheetModals)
      .environmentObject(sheetSwipe)
      .luminousModalHost(sheetModals)
      .overlay(alignment: .top) { LuminousToast(text: $model.banner) }
      .onChange(of: model.playback.errorMessage) { _, msg in
        guard let msg else { return }
        sheetModals.presentNotice(
          title: L10n.t(.playbackNoticeTitle, language: model.resolvedLanguage), message: msg)
        model.playback.errorMessage = nil
      }
  }
}

/// Hosts `SettingsView` with its own `LuminousModalPresenter` so cache-clear confirm appears above
/// the sheet.
private struct SettingsSheetHost: View {
  @ObservedObject var model: AppModel
  @StateObject private var sheetModals = LuminousModalPresenter()

  var body: some View {
    SettingsView()
      .environment(\.appLanguage, model.resolvedLanguage)
      .environment(\.locale, Locale(identifier: model.resolvedLanguage.localeIdentifier))
      .environmentObject(model)
      .environmentObject(model.playback)
      .environmentObject(model.guitar)
      .environmentObject(model.studio)
      .environmentObject(sheetModals)
      .luminousModalHost(sheetModals)
      .overlay(alignment: .top) { LuminousToast(text: $model.banner) }
  }
}

/// Floating frosted-glass 3-tab capsule dock (`Library` / `Playlists` / `Tone`) with animated
/// warm-amber active pill and live guitar monitoring LED indicator.
struct LuminousTabDock: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  @Binding var selection: RootTab
  let namespace: Namespace.ID
  var guitarLiveActive = false
  let onSwitch: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      tabButton(.library, title: L10n.t(.tabLibrary, language: lang), systemImage: "music.note")
      tabButton(
        .playlists, title: L10n.t(.tabPlaylists, language: lang), systemImage: "text.badge.plus")
      tabButton(
        .tone, title: L10n.t(.tabTone, language: lang), systemImage: nil, useAmpIcon: true,
        showLiveDot: guitarLiveActive)
    }
    .padding(4)
    .frame(height: 56)
    .background {
      ZStack {
        Capsule().fill(.ultraThinMaterial)
        Capsule().fill(LuminousPalette.dockFill(scheme))
      }
    }
    .overlay {
      Capsule()
        .strokeBorder(
          LinearGradient(
            colors: [LuminousPalette.topSpecular(scheme), LuminousPalette.glassBorder(scheme)],
            startPoint: .top, endPoint: .bottom),
          lineWidth: 1)
    }
    .shadow(
      color: scheme == .dark ? Color.black.opacity(0.48) : Color.black.opacity(0.11),
      radius: 18, y: 8)
  }

  private func tabButton(
    _ tab: RootTab, title: String, systemImage: String?, useAmpIcon: Bool = false,
    showLiveDot: Bool = false
  ) -> some View {
    let active = selection == tab
    return Button {
      guard selection != tab else { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      onSwitch()
      withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
        selection = tab
      }
    } label: {
      VStack(spacing: 2) {
        ZStack(alignment: .topTrailing) {
          if useAmpIcon {
            AmpCabinetVectorIcon(size: 18, lineWidth: active ? 2.0 : 1.75)
              .frame(height: 19)
          } else if let systemImage {
            Image(systemName: systemImage)
              .font(.system(size: 17, weight: active ? .bold : .medium))
          }
          if showLiveDot {
            Circle()
              .fill(LuminousPalette.emerald)
              .frame(width: 6.5, height: 6.5)
              .shadow(color: LuminousPalette.emerald.opacity(0.75), radius: 4)
              .offset(x: 6, y: -1)
          }
        }
        Text(title)
          .font(.system(size: 10.5, weight: active ? .bold : .semibold))
      }
      .foregroundStyle(
        active ? LuminousPalette.accentText(scheme) : LuminousPalette.inkMuted(scheme)
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background {
        if active {
          Capsule()
            .fill(
              LinearGradient(
                colors: [
                  LuminousPalette.coral.opacity(scheme == .dark ? 0.24 : 0.18),
                  LuminousPalette.amber.opacity(scheme == .dark ? 0.18 : 0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing)
            )
            .overlay {
              Capsule()
                .strokeBorder(
                  LuminousPalette.coral.opacity(scheme == .dark ? 0.32 : 0.22), lineWidth: 0.75)
            }
            .matchedGeometryEffect(id: "activePlayTabPill", in: namespace)
        }
      }
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(active ? .isSelected : [])
    .accessibilityLabel(title)
  }
}

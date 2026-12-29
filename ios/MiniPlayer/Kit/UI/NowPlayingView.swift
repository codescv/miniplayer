// Now Playing: Concept C Luminous Glass hero screens — 听歌模式 (Casual) with chromatic
// album-art ambient glow, glowing scrub bar, hero Play/Pause orb, and strictly 3-control
// bottom glass capsule (Guitar · 词 · Add-to-Playlist); and 练习模式 (Practice Workbench)
// with compact header card, 240-bar WaveformLoopRuler, compact transport, and 2-row deck.

import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct NowPlayingView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var modals: LuminousModalPresenter
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  @State private var editing: Track?
  @State private var details: Track?
  @State private var showQueue = false
  @State private var showSleep = false
  @State private var showLyrics = false
  @State private var videoFullscreen = false
  @State private var scrubMs: Double?
  @State private var lastRestartTap: Date?
  @State private var artworkTint: Color?

  var body: some View {
    ZStack {
      LuminousBackdrop(
        style: playback.practiceModeActive
          ? .practice(artworkTint)
          : .nowPlaying(artworkTint))

      VStack(spacing: 0) {
        topBar
        if let track = playback.currentTrack {
          if playback.practiceModeActive {
            ScrollView {
              VStack(spacing: 10) {
                practiceContent(track)
              }
              .padding(.horizontal, 14)
              .padding(.top, 4)
              .padding(.bottom, 26)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
          } else {
            casualLayout(track)
          }
        } else {
          Spacer()
          EmptyStateView(
            symbol: "play.circle",
            title: L10n.t(.nowPlayingEmptyTitle, language: lang),
            message: L10n.t(.nowPlayingEmptyMessage, language: lang)
          )
            .padding(.horizontal, 24)
          Spacer()
        }
      }
      .animation(.spring(response: 0.34, dampingFraction: 0.84), value: playback.practiceModeActive)
    }
    .sheet(item: $editing) { t in
      MetadataEditorView(track: t)
        .environmentObject(model)
        .environment(\.appLanguage, lang)
    }
    .sheet(item: $details) { t in
      FileDetailsSheet(track: t)
        .environmentObject(model)
        .environment(\.appLanguage, lang)
    }
    .sheet(isPresented: $showQueue) {
      QueueSheet()
        .environmentObject(model)
        .environmentObject(playback)
        .environment(\.appLanguage, lang)
    }
    .sheet(isPresented: $showSleep) {
      SleepTimerSheet()
        .environmentObject(playback)
        .environment(\.appLanguage, lang)
    }
    .fullScreenCover(isPresented: $videoFullscreen) {
      FullscreenVideoView()
        .environmentObject(model)
        .environmentObject(playback)
        .environment(\.appLanguage, lang)
    }
    .onChange(of: playback.currentTrack?.id) { _, _ in
      artworkTint = nil
    }
  }

  // MARK: Top bar

  private var topBar: some View {
    HStack(spacing: 6) {
      LuminousGlassIconButton(
        systemImage: "chevron.down",
        size: 36,
        iconSize: 15,
        accessibilityLabel: L10n.t(.nowPlayingCollapseAccessibility, language: lang)
      ) {
        dismiss()
      }

      Spacer(minLength: 4)

      if playback.practiceModeActive {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          playback.setPracticeMode(false)
        } label: {
          PillLabel(
            text: L10n.t(.nowPlayingPracticeExitPill, language: lang),
            showPickMark: true,
            active: true,
            tint: LuminousPalette.coral)
        }
        .buttonStyle(.plain)
      } else {
        Text(L10n.t(.nowPlayingTitle, language: lang))
          .font(.subheadline.weight(.bold))
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
      }

      Spacer(minLength: 4)

      if let track = playback.currentTrack {
        HStack(spacing: 6) {
          if track.kind == .video {
            LuminousGlassIconButton(
              systemImage: "arrow.up.left.and.arrow.down.right",
              size: 36,
              iconSize: 14,
              accessibilityLabel: L10n.t(.nowPlayingFullscreenAccessibility, language: lang)
            ) {
              videoFullscreen = true
            }
          }

          if !playback.practiceModeActive {
            LuminousGlassIconButton(
              systemImage: "moon.stars",
              size: 36,
              iconSize: 14,
              tint: playback.isSleepTimerActive ? LuminousPalette.accentText(scheme) : nil,
              badgeText: playback.sleepRemainingMinutes.map(String.init),
              accessibilityLabel: L10n.t(.nowPlayingSleepTimer, language: lang)
            ) {
              showSleep = true
            }
          }

          LuminousGlassIconButton(
            systemImage: "list.bullet",
            size: 36,
            iconSize: 14,
            accessibilityLabel: L10n.t(.nowPlayingQueueTitle, language: lang)
          ) {
            showQueue = true
          }

          Menu {
            Button {
              editing = track
            } label: {
              Label(L10n.t(.trackMenuEditTags, language: lang), systemImage: "text.badge.checkmark")
            }
            AddToPlaylistMenu(tracks: [track])
            Button {
              showSleep = true
            } label: {
              Label(L10n.t(.nowPlayingSleepTimer, language: lang), systemImage: "moon.stars")
            }
            if track.kind == .video {
              Picker(
                selection: Binding(
                  get: { playback.videoPreciseSeek }, set: { playback.videoPreciseSeek = $0 })
              ) {
                Text(L10n.t(.nowPlayingVideoSeekAuto, language: lang)).tag(false)
                Text(L10n.t(.nowPlayingVideoSeekPrecise, language: lang)).tag(true)
              } label: {
                Label(L10n.t(.nowPlayingVideoSeekMode, language: lang), systemImage: "film.stack")
              }
              .pickerStyle(.menu)
            }
            Button {
              details = track
            } label: {
              Label(L10n.t(.nowPlayingFileDetails, language: lang), systemImage: "info.circle")
            }
          } label: {
            Image(systemName: "ellipsis")
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .frame(width: 36, height: 36)
              .background {
                ZStack {
                  Circle().fill(.ultraThinMaterial)
                  Circle().fill(LuminousPalette.glassFill(scheme, strong: true))
                }
              }
              .overlay {
                Circle()
                  .strokeBorder(
                    LinearGradient(
                      colors: [
                        LuminousPalette.topSpecular(scheme), LuminousPalette.glassBorder(scheme),
                      ],
                      startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
              }
              .shadow(color: LuminousPalette.cardShadow(scheme), radius: 8, y: 3)
          }
          .accessibilityLabel(L10n.t(.more, language: lang))
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 14)
    .padding(.bottom, 8)
  }

  // MARK: Casual (听歌模式)

  private func casualLayout(_ track: Track) -> some View {
    GeometryReader { geo in
      let artSize = min(286, max(220, geo.size.width - 76))
      ScrollView {
        VStack(spacing: 18) {
          Group {
            if track.kind == .video {
              VideoPracticeSurface(track: track)
                .padding(.top, 4)
            } else if showLyrics {
              SyncedLyricsCanvas(track: track, clock: playback.clock)
                .frame(height: artSize)
                .luminousCard(cornerRadius: 26)
            } else {
              ZStack {
                // Soft chromatic album-art halo
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                  .fill(
                    RadialGradient(
                      colors: [
                        (artworkTint ?? LuminousPalette.coral).opacity(
                          scheme == .dark ? 0.56 : 0.42),
                        LuminousPalette.violet.opacity(scheme == .dark ? 0.30 : 0.18),
                        .clear,
                      ],
                      center: .center,
                      startRadius: 10,
                      endRadius: artSize * 0.65)
                  )
                  .frame(width: artSize + 24, height: artSize + 24)
                  .blur(radius: 20)
                  .offset(y: 12)

                ArtworkView(
                  url: model.artworkURL(for: track),
                  size: artSize,
                  symbol: "music.note",
                  seed: track.displayTitle,
                  cornerRadius: 26,
                  onImageLoaded: { img in
                    if let img {
                      Task.detached(priority: .utility) {
                        let c = ArtworkColorExtractor.dominantColor(from: img)
                        await MainActor.run { artworkTint = c }
                      }
                    } else {
                      artworkTint = nil
                    }
                  }
                )
                .shadow(
                  color: Color.black.opacity(scheme == .dark ? 0.48 : 0.20),
                  radius: 22, y: 12)
              }
              .contentShape(Rectangle())
              .onTapGesture {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                  showLyrics = true
                }
              }
              .accessibilityAddTraits(.isButton)
              .accessibilityLabel(L10n.t(.nowPlayingShowLyricsAccessibility, language: lang))
            }
          }
          .padding(.top, 6)

          titleBlock(track)
          LoopScrubber(clock: playback.clock, scrubMs: $scrubMs)
          casualTransport

          Spacer(minLength: 10)

          casualBottomGlassBar(track)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
        .frame(minHeight: geo.size.height)
      }
      .scrollIndicators(.hidden)
    }
  }

  private func titleBlock(_ track: Track) -> some View {
    let ext = (track.location.fileName as NSString).pathExtension.uppercased()
    return VStack(spacing: 5) {
      Text(track.displayTitle)
        .font(.system(size: 22, weight: .bold, design: .rounded))
        .tracking(-0.4)
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        .multilineTextAlignment(.center)
        .lineLimit(2)

      HStack(spacing: 7) {
        Text("\(track.displayArtist) · \(track.displayAlbum)")
          .font(.subheadline)
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .lineLimit(1)
        if !ext.isEmpty {
          Text(ext)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(LuminousPalette.inkSecondary(scheme))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(LuminousPalette.pillMuted(scheme)))
            .overlay {
              Capsule().strokeBorder(LuminousPalette.glassBorder(scheme), lineWidth: 0.75)
            }
        }
      }
    }
  }

  /// Shuffle · Previous · Play/Pause Orb · Next · Repeat mode.
  private var casualTransport: some View {
    HStack {
      Button {
        playback.toggleShuffle()
      } label: {
        Image(systemName: "shuffle")
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(
            playback.shuffleEnabled
              ? LuminousPalette.accentText(scheme)
              : LuminousPalette.inkMuted(scheme)
          )
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        L10n.t(
          playback.shuffleEnabled
            ? .nowPlayingShuffleOnAccessibility : .nowPlayingShuffleOffAccessibility,
          language: lang))

      Spacer()

      Button {
        playback.previousTrack()
      } label: {
        Image(systemName: "backward.fill")
          .font(.system(size: 24, weight: .semibold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .frame(width: 48, height: 48)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.t(.nowPlayingPreviousAccessibility, language: lang))

      Spacer()

      playPauseOrb(size: 66, iconSize: 25)

      Spacer()

      Button {
        playback.next()
      } label: {
        Image(systemName: "forward.fill")
          .font(.system(size: 24, weight: .semibold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .frame(width: 48, height: 48)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.t(.miniPlayerNextAccessibility, language: lang))

      Spacer()

      Button {
        playback.cycleRepeatMode()
      } label: {
        Image(systemName: repeatSymbol)
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(
            playback.repeatMode == .off
              ? LuminousPalette.inkMuted(scheme)
              : LuminousPalette.accentText(scheme)
          )
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(playback.repeatMode.label(in: lang))
    }
    .padding(.horizontal, 4)
  }

  /// Bottom frosted glass bar: STRICTLY ONLY 3 real controls (Guitar · centered lyrics ·
  /// Add-to-Playlist).
  private func casualBottomGlassBar(_ track: Track) -> some View {
    ZStack {
      // Left: Practice Mode toggle (Custom Guitar Vector Icon)
      HStack {
        Button {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          playback.setPracticeMode(true)
        } label: {
          GuitarVectorIcon(size: 21, lineWidth: 1.95)
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t(.nowPlayingEnterPracticeAccessibility, language: lang))

        Spacer()

        // Right: Add to Playlist
        AddToPlaylistMenu(tracks: [track])
          .labelStyle(.iconOnly)
          .font(.system(size: 19, weight: .semibold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .frame(width: 44, height: 44)
      }

      // Perfectly centered lyrics toggle
      if track.kind == .audio {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            showLyrics.toggle()
          }
        } label: {
          Text(L10n.t(.nowPlayingLyricsPill, language: lang))
            .font(.subheadline.weight(.bold))
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
            .background {
              if showLyrics {
                Capsule().fill(LuminousPalette.playGradient)
              } else {
                Capsule().fill(LuminousPalette.pillMuted(scheme))
              }
            }
            .foregroundStyle(showLyrics ? Color.white : LuminousPalette.inkPrimary(scheme))
            .shadow(
              color: showLyrics ? LuminousPalette.coral.opacity(0.36) : .clear,
              radius: 10, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          L10n.t(
            showLyrics ? .nowPlayingHideLyricsAccessibility : .nowPlayingShowLyricsAccessibility,
            language: lang))
      }
    }
    .padding(.horizontal, 12)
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
      color: scheme == .dark ? Color.black.opacity(0.42) : Color.black.opacity(0.08),
      radius: 16, y: 6)
  }

  private var repeatSymbol: String {
    switch playback.repeatMode {
    case .all: return "repeat"
    case .one: return "repeat.1"
    case .off: return "arrow.right.to.line"
    }
  }

  private func playPauseOrb(size: CGFloat, iconSize: CGFloat) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      playback.togglePlayPause()
    } label: {
      Image(
        systemName: playback.isPlaying || playback.isCountingIn ? "pause.fill" : "play.fill"
      )
      .font(.system(size: iconSize, weight: .bold))
      .foregroundStyle(.white)
      .offset(x: (playback.isPlaying || playback.isCountingIn) ? 0 : 1.5)
      .frame(width: size, height: size)
      .background(Circle().fill(LuminousPalette.playGradient))
      .overlay {
        Circle()
          .strokeBorder(
            LinearGradient(
              colors: [Color.white.opacity(0.50), Color.white.opacity(0.08)],
              startPoint: .top, endPoint: .bottom),
            lineWidth: 1.2)
      }
      .shadow(color: LuminousPalette.coral.opacity(0.45), radius: 16, y: 8)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      L10n.t(playback.isPlaying || playback.isCountingIn ? .pause : .play, language: lang))
  }

  // MARK: Practice (练习模式 — HERO)

  @ViewBuilder
  private func practiceContent(_ track: Track) -> some View {
    if track.kind == .video {
      VideoPracticeSurface(track: track)
    }

    // Compact frosted track header card
    HStack(spacing: 10) {
      if track.kind == .audio {
        ArtworkView(
          url: model.artworkURL(for: track),
          size: 42,
          symbol: "music.note",
          seed: track.displayTitle,
          cornerRadius: 11,
          onImageLoaded: { img in
            if let img, artworkTint == nil {
              Task.detached(priority: .utility) {
                let c = ArtworkColorExtractor.dominantColor(from: img)
                await MainActor.run { artworkTint = c }
              }
            }
          }
        )
        .shadow(color: LuminousPalette.coral.opacity(0.24), radius: 6, y: 2)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(track.displayTitle)
          .font(.subheadline.weight(.bold))
          .foregroundStyle(LuminousPalette.inkPrimary(scheme))
          .lineLimit(1)
        Text(playback.practiceSubtitle)
          .font(.system(size: 11, weight: .semibold, design: .monospaced))
          .foregroundStyle(LuminousPalette.accentText(scheme))
          .lineLimit(1)
      }
      Spacer(minLength: 4)
      if playback.isCountingIn {
        BadgePill(
          text: L10n.t(.nowPlayingCountInActive, language: lang), tint: LuminousPalette.coral)
      } else if playback.countInMode == .beat4 {
        BadgePill(
          text: L10n.t(.nowPlayingCountInBadge, language: lang), tint: LuminousPalette.coral)
      }
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 8)
    .luminousCard(cornerRadius: 16)

    PracticeRulerSection(track: track, clock: playback.clock)
    practiceTransport
    PracticeDeckView(track: track)
  }

  /// Restart current section (double tap → 0:00) · -5s · Play/Pause Orb · +5s · Next.
  private var practiceTransport: some View {
    HStack {
      Button {
        let now = Date()
        if let last = lastRestartTap, now.timeIntervalSince(last) < 0.4 {
          playback.seek(toMs: 0)
          lastRestartTap = nil
        } else {
          playback.restartCurrentSection()
          lastRestartTap = now
        }
      } label: {
        Image(systemName: "backward.end.fill")
          .font(.system(size: 20, weight: .semibold))
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.t(.practiceRestartSectionAccessibility, language: lang))

      Spacer()

      Button {
        playback.skip(bySeconds: -5)
      } label: {
        Image(systemName: "gobackward.5")
          .font(.system(size: 21, weight: .semibold))
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.t(.nowPlayingRewind5sAccessibility, language: lang))

      Spacer()

      playPauseOrb(size: 50, iconSize: 20)

      Spacer()

      Button {
        playback.skip(bySeconds: 5)
      } label: {
        Image(systemName: "goforward.5")
          .font(.system(size: 21, weight: .semibold))
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.t(.nowPlayingForward5sAccessibility, language: lang))

      Spacer()

      Button {
        playback.next()
      } label: {
        Image(systemName: "forward.fill")
          .font(.system(size: 20, weight: .semibold))
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.t(.miniPlayerNextAccessibility, language: lang))
    }
    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
    .padding(.horizontal, 10)
    .padding(.vertical, 2)
  }
}

// MARK: - Video Surface (Modern MagnifyGesture 1.0x–4.0x zoom + pan + mirror)

/// `AVPlayerLayer` host. The layer is detached from the player while the app is in the background
/// (QA1668, via `PlayerLayerAttachment`) so locking the screen keeps the video's audio playing;
/// `updateUIView` goes through the attachment so SwiftUI never re-attaches it while backgrounded.
struct PlayerLayerView: UIViewRepresentable {
  let player: AVPlayer
  var gravity: AVLayerVideoGravity = .resizeAspect

  final class LayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private(set) lazy var attachment = PlayerLayerAttachment(layer: playerLayer)
  }

  func makeUIView(context: Context) -> LayerView {
    let v = LayerView()
    v.backgroundColor = .black
    v.attachment.player = player
    v.playerLayer.videoGravity = gravity
    return v
  }

  func updateUIView(_ v: LayerView, context: Context) {
    if v.attachment.player !== player { v.attachment.player = player }
    if v.playerLayer.videoGravity != gravity { v.playerLayer.videoGravity = gravity }
  }

  static func dismantleUIView(_ v: LayerView, coordinator: ()) {
    v.attachment.player = nil
  }
}

struct VideoPracticeSurface: View {
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.appLanguage) private var lang
  let track: Track
  var fillsScreen = false
  @State private var zoom: CGFloat = 1
  @State private var baseZoom: CGFloat = 1
  @State private var offset: CGSize = .zero
  @State private var baseOffset: CGSize = .zero

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .topLeading) {
        Color.black
        if let player = playback.videoPlayer {
          PlayerLayerView(player: player)
            .scaleEffect(x: playback.videoMirror ? -1 : 1, y: 1)
            .scaleEffect(zoom)
            .offset(offset)
        } else if let renderer = playback.customVideoRenderer {
          // VP9 / VP8 / AV1: hybrid decoder → AVSampleBufferDisplayLayer.
          SampleBufferLayerView(renderer: renderer)
            .scaleEffect(x: playback.videoMirror ? -1 : 1, y: 1)
            .scaleEffect(zoom)
            .offset(offset)
        }
        if zoom > 1.01 {
          Button {
            withAnimation(.snappy) { reset() }
          } label: {
            Text(L10n.f(.videoZoomReset, language: lang, Double(zoom)))
              .font(.caption.weight(.semibold).monospacedDigit())
              .foregroundStyle(.white)
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(.ultraThinMaterial, in: Capsule())
          }
          .buttonStyle(.plain)
          .padding(8)
        }
        if playback.videoMirror {
          Text(L10n.t(.videoMirrorBadge, language: lang))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .topTrailing)
        }
      }
      .clipped()
      .contentShape(Rectangle())
      .onTapGesture { playback.togglePlayPause() }
      .gesture(
        MagnifyGesture()
          .onChanged { v in zoom = min(4, max(1, baseZoom * v.magnification)) }
          .onEnded { _ in
            baseZoom = zoom
            if zoom <= 1.01 { reset() } else { clamp(geo.size) }
          }
      )
      .simultaneousGesture(
        DragGesture(minimumDistance: 4)
          .onChanged { v in
            offset = CGSize(
              width: baseOffset.width + v.translation.width,
              height: baseOffset.height + v.translation.height)
            clamp(geo.size)
          }
          .onEnded { _ in baseOffset = offset },
        including: zoom > 1.01 ? .all : .subviews)
    }
    .modifier(VideoAspect(aspect: fillsScreen ? nil : aspect))
    .clipShape(.rect(cornerRadius: fillsScreen ? 0 : 18, style: .continuous))
    .onChange(of: track.id) { _, _ in reset() }
    .accessibilityLabel(L10n.t(.videoSurfaceAccessibility, language: lang))
  }

  private var aspect: CGFloat {
    if let renderer = playback.customVideoRenderer { return renderer.displayAspect }
    return track.videoWidth > 0 && track.videoHeight > 0
      ? CGFloat(track.videoWidth) / CGFloat(track.videoHeight) : 16 / 9
  }

  private func reset() {
    zoom = 1
    baseZoom = 1
    offset = .zero
    baseOffset = .zero
  }

  private func clamp(_ size: CGSize) {
    let maxX = size.width * (zoom - 1) / 2
    let maxY = size.height * (zoom - 1) / 2
    offset = CGSize(
      width: min(max(offset.width, -maxX), maxX), height: min(max(offset.height, -maxY), maxY))
  }
}

private struct VideoAspect: ViewModifier {
  let aspect: CGFloat?

  func body(content: Content) -> some View {
    if let aspect {
      content.aspectRatio(aspect, contentMode: .fit)
    } else {
      content
    }
  }
}

struct FullscreenVideoView: View {
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.dismiss) private var dismiss
  @Environment(\.appLanguage) private var lang

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.black.ignoresSafeArea()
      if let track = playback.currentTrack {
        VideoPracticeSurface(track: track, fillsScreen: true).ignoresSafeArea()
      }
      HStack {
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark").font(.headline).frame(width: 40, height: 40)
            .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(L10n.t(.videoExitFullscreenAccessibility, language: lang))
        Spacer()
        FullscreenTimestampPill(clock: playback.clock)
      }
      .foregroundStyle(.white)
      .padding(16)
    }
    .onAppear { Self.requestOrientation(.landscapeRight) }
    .onDisappear { Self.requestOrientation(.portrait) }
  }

  static func requestOrientation(_ mask: UIInterfaceOrientationMask) {
    guard
      let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
    else { return }
    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
  }
}

private struct FullscreenTimestampPill: View {
  @ObservedObject var clock: PlaybackClock

  var body: some View {
    Text(
      PracticeMath.formatTimestamp(clock.positionMs) + " / "
        + PracticeMath.formatTimestamp(clock.durationMs)
    )
    .font(.caption.monospacedDigit())
    .padding(.horizontal, 10).padding(.vertical, 5)
    .background(.ultraThinMaterial, in: Capsule())
  }
}

// MARK: - Synced Lyrics

struct SyncedLyricsCanvas: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let track: Track
  @ObservedObject var clock: PlaybackClock
  @State private var doc: LrcDocument?
  @State private var loading = false
  @State private var message: String?
  @State private var loadingLocal = true

  var body: some View {
    Group {
      if let doc, !doc.isEmpty {
        lyrics(doc)
      } else if loadingLocal {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VStack(spacing: 14) {
          Image(systemName: "text.quote")
            .font(.system(size: 32, weight: .light))
            .foregroundStyle(LuminousPalette.accentText(scheme))
          Text(message ?? L10n.t(.lyricsEmpty, language: lang))
            .font(.subheadline)
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
          Button {
            Task { await fetch() }
          } label: {
            Group {
              if loading {
                ProgressView().tint(.white)
              } else {
                Label(
                  L10n.t(.lyricsFetchButton, language: lang), systemImage: "icloud.and.arrow.down"
                )
                  .font(.footnote.weight(.bold))
              }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(LuminousPalette.playGradient))
          }
          .buttonStyle(.plain)
          .disabled(loading)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task(id: track.id) { await loadLocal() }
  }

  private func lyrics(_ doc: LrcDocument) -> some View {
    let active = doc.activeLineIndex(atMs: clock.positionMs)
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 14) {
          ForEach(Array(doc.lines.enumerated()), id: \.offset) { i, line in
            Text(line.text.isEmpty ? "·" : line.text)
              .font(i == active ? .headline.weight(.bold) : .subheadline.weight(.medium))
              .foregroundStyle(
                i == active
                  ? LuminousPalette.accentText(scheme)
                  : LuminousPalette.inkMuted(scheme)
              )
              .shadow(
                color: i == active ? LuminousPalette.coral.opacity(0.26) : .clear,
                radius: 10
              )
              .multilineTextAlignment(.center)
              .frame(maxWidth: .infinity)
              .id(i)
              .contentShape(Rectangle())
              .onTapGesture {
                if doc.isSynced { playback.seek(toMs: line.timeMs) }
              }
          }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 100)
      }
      .scrollIndicators(.hidden)
      .onChange(of: active) { _, idx in
        guard let idx else { return }
        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(idx, anchor: .center) }
      }
      .onAppear {
        if let active { proxy.scrollTo(active, anchor: .center) }
      }
    }
    .mask(
      LinearGradient(
        colors: [.clear, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
  }

  /// Sidecar `.lrc` → embedded synced → cached LRCLIB → embedded plain, read off the main thread
  /// while the root's security scope is held (cache only when the file is offline).
  private func loadLocal() async {
    doc = nil
    message = nil
    loadingLocal = true
    let t = track
    let scanner = model.scanner
    let local = await Task.detached(priority: .userInitiated) { () -> LrcDocument? in
      let found = await scanner.withAsyncFileAccess(t) { url in
        await LyricsStore.loadLocalLyrics(trackID: t.id, mediaURL: url)
      }
      // `nil` means the root is offline: fall back to the LRCLIB cache.
      if let found { return found }
      return LyricsStore.load(trackID: t.id)
    }.value
    guard !Task.isCancelled else { return }
    doc = local
    loadingLocal = false
  }

  private func fetch() async {
    loading = true
    defer { loading = false }
    let t = track
    do {
      if let raw = try await LyricsClient().fetchRaw(query: MetadataQuery.from(t)) {
        LyricsStore.save(raw, trackID: t.id)
        guard playback.currentTrack?.id == t.id, !Task.isCancelled else { return }
        doc = LrcParser.parse(raw)
        message = nil
      } else {
        message = L10n.t(.lyricsNotFound, language: lang)
      }
    } catch {
      message = L10n.f(.lyricsFetchFailed, language: lang, error.localizedDescription)
    }
  }
}

// MARK: - Queue & Sleep Timer Sheets (Luminous Glass)

struct QueueSheet: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  @StateObject private var queueSwipe = SwipeRowCoordinator()

  var body: some View {
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)
        ScrollView {
          LazyVStack(spacing: 9) {
            ForEach(Array(playback.queue.enumerated()), id: \.element.id) { i, entry in
              LuminousSwipeRow(
                coordinator: queueSwipe,
                rowID: "q-\(entry.id.uuidString)",
                actions: [
                  LuminousSwipeAction(
                    id: "qrm-\(entry.id.uuidString)",
                    title: L10n.t(.swipeRemove, language: lang),
                    systemImage: "trash",
                    style: .crimson
                  ) {
                    playback.removeFromQueue(at: i)
                  }
                ]
              ) {
                Button {
                  queueSwipe.closeAll()
                  playback.jump(toQueueIndex: i)
                } label: {
                  HStack(spacing: 10) {
                    if i == playback.index {
                      Image(systemName: "speaker.wave.2.fill")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(LuminousPalette.accentText(scheme))
                        .frame(width: 22)
                    } else {
                      Text("\(i + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(LuminousPalette.inkMuted(scheme))
                        .frame(width: 22)
                    }
                    TrackRow(track: entry.track)
                  }
                  .padding(.horizontal, 12)
                  .padding(.vertical, 10)
                  .luminousCard(cornerRadius: 16)
                }
                .buttonStyle(.plain)
              }
            }
          }
          .padding(.horizontal, 16)
          .padding(.top, 8)
          .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
      }
      .navigationTitle(L10n.t(.nowPlayingQueueTitle, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.t(.done, language: lang)) { dismiss() }
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

struct SleepTimerSheet: View {
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang

  var body: some View {
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)
        ScrollView {
          VStack(spacing: 10) {
            if let m = playback.sleepRemainingMinutes {
              HStack {
                Image(systemName: "moon.stars.fill")
                  .foregroundStyle(LuminousPalette.accentText(scheme))
                Text(L10n.f(.sleepRemainingNotice, language: lang, m))
                  .font(.subheadline.weight(.bold))
                  .foregroundStyle(LuminousPalette.accentText(scheme))
                Spacer()
              }
              .padding(14)
              .luminousCard(cornerRadius: 16)
            } else if playback.sleepAfterCurrentTrack {
              HStack {
                Image(systemName: "moon.stars.fill")
                  .foregroundStyle(LuminousPalette.accentText(scheme))
                Text(L10n.t(.sleepAfterTrackNotice, language: lang))
                  .font(.subheadline.weight(.bold))
                  .foregroundStyle(LuminousPalette.accentText(scheme))
                Spacer()
              }
              .padding(14)
              .luminousCard(cornerRadius: 16)
            }

            VStack(spacing: 2) {
              ForEach([15, 30, 45, 60], id: \.self) { m in
                Button {
                  playback.setSleepTimer(minutes: m)
                  dismiss()
                } label: {
                  HStack {
                    Text(L10n.f(.sleepMinutesOption, language: lang, m))
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                    Spacer()
                    Image(systemName: "clock")
                      .font(.footnote)
                      .foregroundStyle(LuminousPalette.inkMuted(scheme))
                  }
                  .padding(.horizontal, 16)
                  .padding(.vertical, 14)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if m != 60 { Divider().overlay(LuminousPalette.glassBorder(scheme)) }
              }
            }
            .luminousCard(cornerRadius: 20)

            Button {
              playback.setSleepAfterCurrentTrack()
              dismiss()
            } label: {
              HStack {
                Text(L10n.t(.sleepAfterCurrentTrack, language: lang))
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                Spacer()
                Image(systemName: "stop.circle")
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
              }
              .padding(.horizontal, 16)
              .padding(.vertical, 14)
              .luminousCard(cornerRadius: 18)
            }
            .buttonStyle(.plain)

            if playback.isSleepTimerActive {
              Button {
                playback.cancelSleepTimer()
                dismiss()
              } label: {
                Text(L10n.t(.sleepTurnOff, language: lang))
                  .font(.subheadline.weight(.bold))
                  .foregroundStyle(.white)
                  .frame(maxWidth: .infinity)
                  .frame(height: 46)
                  .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                      .fill(LuminousPalette.crimsonGradient))
              }
              .buttonStyle(.plain)
            }
          }
          .padding(16)
        }
      }
      .navigationTitle(L10n.t(.nowPlayingSleepTimer, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.t(.cancel, language: lang)) { dismiss() }
        }
      }
    }
    .presentationDetents([.medium])
  }
}

// MARK: - Fluid Glowing Scrubber (Casual)

struct LoopScrubber: View {
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  @ObservedObject var clock: PlaybackClock
  @Binding var scrubMs: Double?

  var body: some View {
    VStack(spacing: 4) {
      GeometryReader { geo in
        let w = geo.size.width
        let fillW = max(6, w * fraction)
        ZStack(alignment: .leading) {
          Capsule()
            .fill(LuminousPalette.pillMuted(scheme))
            .frame(height: 6)

          Capsule()
            .fill(LuminousPalette.playGradient)
            .frame(width: fillW, height: 6)
            .shadow(color: LuminousPalette.coral.opacity(0.55), radius: 8, y: 0)

          Circle()
            .fill(Color.white)
            .overlay {
              Circle().strokeBorder(LuminousPalette.coral, lineWidth: 2.5)
            }
            .frame(width: 15, height: 15)
            .shadow(color: LuminousPalette.coral.opacity(0.52), radius: 7, y: 2)
            .offset(x: min(max(0, w * fraction - 7.5), max(0, w - 15)))
        }
        .frame(height: 30)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { v in
              scrubMs = Double(max(0, min(1, v.location.x / max(1, w)))) * Double(duration)
            }
            .onEnded { _ in
              if let s = scrubMs { playback.seek(toMs: Int64(s)) }
              scrubMs = nil
            })
      }
      .frame(height: 30)
      .accessibilityElement()
      .accessibilityLabel(L10n.t(.nowPlayingProgressAccessibility, language: lang))
      .accessibilityValue(PracticeMath.formatDuration(position))
      .accessibilityAdjustableAction { dir in
        playback.skip(bySeconds: dir == .increment ? 5 : -5)
      }

      HStack {
        Text(PracticeMath.formatDuration(position))
        Spacer()
        Text("-" + PracticeMath.formatDuration(max(0, duration - position)))
      }
      .font(.system(size: 11, weight: .medium, design: .monospaced))
      .foregroundStyle(LuminousPalette.inkMuted(scheme))
    }
  }

  private var duration: Int64 { max(1, clock.durationMs) }
  private var position: Int64 { scrubMs.map { Int64($0) } ?? clock.positionMs }
  private var fraction: CGFloat { CGFloat(min(1, max(0, Double(position) / Double(duration)))) }
}

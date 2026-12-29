// Shared SwiftUI components: Concept C Luminous Glass artwork, editorial track rows,
// add-to-playlist menu, fused floating glass mini-player pill, and frosted pill labels.

import SwiftUI
import UIKit

/// Brand accent tokens matching Concept C (Luminous Glass / Warm Vermilion Pick).
enum PlayTheme {
  static let accent = LuminousPalette.coral
  static let loop = LuminousPalette.amber
  static let cornerRadius: CGFloat = 14
}

/// Loads cached artwork off the main thread with a bespoke geometric editorial fallback.
struct ArtworkView: View {
  let url: URL?
  var size: CGFloat = 44
  var symbol: String = "music.note"
  var seed: String = "Play"
  var cornerRadius: CGFloat? = nil
  var onImageLoaded: ((UIImage?) -> Void)? = nil
  @State private var image: UIImage?

  private var resolvedRadius: CGFloat {
    if let cornerRadius { return cornerRadius }
    if size >= 180 { return 26 }
    if size >= 70 { return 16 }
    return 11
  }

  var body: some View {
    ZStack {
      if let image {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
      } else {
        EditorialFallbackArtwork(seed: seed, size: size, isVideo: symbol == "film")
      }
    }
    .frame(width: size, height: size)
    .clipShape(.rect(cornerRadius: resolvedRadius, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: resolvedRadius, style: .continuous)
        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
    }
    .task(id: url) {
      guard let url else {
        image = nil
        onImageLoaded?(nil)
        return
      }
      let path = url.path
      let target = size * UIScreen.main.scale
      let loaded = await Task.detached(priority: .utility) { () -> UIImage? in
        guard let img = UIImage(contentsOfFile: path) else { return nil }
        return img.preparingThumbnail(of: CGSize(width: target, height: target)) ?? img
      }.value
      image = loaded
      onImageLoaded?(loaded)
    }
    .accessibilityHidden(true)
  }
}

struct TrackRow: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.colorScheme) private var scheme
  let track: Track
  var showArtwork = true
  var subtitleOverride: String?

  var body: some View {
    HStack(spacing: 12) {
      if showArtwork {
        ArtworkView(
          url: model.artworkURL(for: track),
          size: 46,
          symbol: track.kind == .video ? "film" : "music.note",
          seed: track.displayTitle)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(track.displayTitle)
          .font(.subheadline.weight(isCurrent ? .bold : .semibold))
          .foregroundStyle(
            isCurrent ? LuminousPalette.accentText(scheme) : LuminousPalette.inkPrimary(scheme)
          )
          .lineLimit(1)
        Text(subtitleOverride ?? "\(track.displayArtist) · \(track.displayAlbum)")
          .font(.caption)
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .lineLimit(1)
      }
      Spacer(minLength: 4)
      if model.bookmarkedTrackIDs.contains(track.id) {
        Image(systemName: "bookmark.fill")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(LuminousPalette.accentText(scheme))
      }
      if let bpm = track.bpm {
        Text("\(Int(bpm.rounded()))")
          .font(.caption2.weight(.semibold).monospacedDigit())
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
          .padding(.horizontal, 7)
          .padding(.vertical, 2.5)
          .background(Capsule().fill(LuminousPalette.pillMuted(scheme)))
          .accessibilityLabel("\(Int(bpm.rounded())) BPM")
      }
      Text(PracticeMath.formatDuration(track.durationMs))
        .font(.caption.monospacedDigit())
        .foregroundStyle(LuminousPalette.inkMuted(scheme))
    }
    .contentShape(Rectangle())
  }

  private var isCurrent: Bool { model.playback.currentTrack?.id == track.id }
}

/// Context menu actions shared by track lists.
struct TrackContextMenu: View {
  @EnvironmentObject var model: AppModel
  let track: Track
  @Binding var editing: Track?

  var body: some View {
    let lang = model.resolvedLanguage
    AddToPlaylistMenu(tracks: [track])
    Button {
      editing = track
    } label: {
      Label(L10n.t(.trackMenuEditTags, language: lang), systemImage: "text.badge.checkmark")
    }
    // Videos too: BPM is detected from their audio track.
    if PracticeAudioSupport.canAnalyzeAudio(of: track) {
      Button {
        Task { await model.detectBPM(track) }
      } label: {
        Label(L10n.t(.trackMenuDetectBpm, language: lang), systemImage: "metronome")
      }
    }
  }
}

struct AddToPlaylistMenu: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.requestNewPlaylist) private var requestNewPlaylist
  let tracks: [Track]

  var body: some View {
    let lang = model.resolvedLanguage
    Menu {
      ForEach(model.playlists) { p in
        Button {
          model.add(tracks, to: p)
        } label: {
          Label(p.name, systemImage: p.isPractice ? "guitars" : "music.note.list")
        }
      }
      Divider()
      Button {
        create(practice: false)
      } label: {
        Label(L10n.t(.newPlaylistAction, language: lang), systemImage: "plus")
      }
      Button {
        create(practice: true)
      } label: {
        Label(L10n.t(.newPracticePlaylistAction, language: lang), systemImage: "guitars")
      }
    } label: {
      Label(L10n.t(.addToPlaylistMenuLabel, language: lang), systemImage: "text.badge.plus")
    }
  }

  private func create(practice: Bool) {
    guard !tracks.isEmpty else { return }
    if let requestNewPlaylist {
      requestNewPlaylist(NewPlaylistRequest(tracks: tracks, isPractice: practice))
    } else {
      let lang = model.resolvedLanguage
      let name =
        tracks.count == 1
        ? tracks[0].displayTitle : L10n.f(.tracksCountShort, language: lang, tracks.count)
      let p = model.createPlaylist(
        name: practice ? L10n.f(.practicePlaylistPrefix, language: lang, name) : name,
        isPractice: practice)
      model.add(tracks, to: p)
    }
  }
}

/// Plays a list starting at a given track.
extension AppModel {
  /// Plays `list` from `track`. Without `practice`, the folder rule decides
  /// (练习文件夹 → Practice Mode).
  func play(_ list: [Track], from track: Track, practice: Bool? = nil) {
    guard let i = list.firstIndex(where: { $0.id == track.id }) else { return }
    playback.play(tracks: list, startIndex: i, forcePractice: practice)
  }
}

struct EmptyStateView: View {
  @Environment(\.colorScheme) private var scheme
  let symbol: String
  var useGuitarIcon = false
  let title: String
  let message: String

  var body: some View {
    VStack(spacing: 12) {
      ZStack {
        Circle()
          .fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.16 : 0.10))
          .frame(width: 64, height: 64)
        if useGuitarIcon {
          GuitarVectorIcon(size: 28, lineWidth: 1.9)
            .foregroundStyle(LuminousPalette.accentText(scheme))
        } else {
          Image(systemName: symbol)
            .font(.system(size: 26, weight: .medium))
            .foregroundStyle(LuminousPalette.accentText(scheme))
        }
      }
      Text(title)
        .font(.headline.weight(.bold))
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
      if !message.isEmpty {
        Text(message)
          .font(.footnote)
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .multilineTextAlignment(.center)
          .lineSpacing(3)
      }
    }
    .padding(28)
    .frame(maxWidth: .infinity)
    .luminousCard(cornerRadius: 22)
  }
}

/// Fused floating frosted-glass Mini-Player pill sitting cleanly above the 2-tab capsule dock.
struct MiniPlayerBar: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @Environment(\.colorScheme) private var scheme
  @Binding var showNowPlaying: Bool

  var body: some View {
    if let track = playback.currentTrack {
      VStack(spacing: 0) {
        // Isolated 10 Hz luminous top progress bar (keeps MiniPlayerBar itself idle during
        // playback)
        MiniPlayerProgressBar(clock: playback.clock)

        HStack(spacing: 10) {
          ArtworkView(
            url: model.artworkURL(for: track),
            size: 38,
            symbol: track.kind == .video ? "film" : "music.note",
            seed: track.displayTitle,
            cornerRadius: 11
          )
          .shadow(color: LuminousPalette.coral.opacity(0.24), radius: 6, y: 2)

          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
              Text(track.displayTitle)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                .lineLimit(1)
              if playback.practiceModeActive {
                Text(L10n.t(.badgePractice, language: model.resolvedLanguage))
                  .font(.system(size: 9.5, weight: .bold))
                  .padding(.horizontal, 6)
                  .padding(.vertical, 1.5)
                  .background(
                    Capsule().fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.24 : 0.16))
                  )
                  .foregroundStyle(LuminousPalette.accentText(scheme))
              }
            }
            if playback.practiceModeActive {
              Text(playback.practiceSubtitle)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(LuminousPalette.accentText(scheme))
                .lineLimit(1)
            } else {
              Text("\(track.displayArtist) · \(track.displayAlbum)")
                .font(.caption2)
                .foregroundStyle(LuminousPalette.inkMuted(scheme))
                .lineLimit(1)
            }
          }

          Spacer(minLength: 4)

          HStack(spacing: 2) {
            Button {
              playback.togglePlayPause()
            } label: {
              Image(
                systemName: playback.isPlaying || playback.isCountingIn ? "pause.fill" : "play.fill"
              )
              .font(.system(size: 16, weight: .semibold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .frame(width: 34, height: 34)
              .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
              L10n.t(
                playback.isPlaying || playback.isCountingIn ? .pause : .play,
                language: model.resolvedLanguage))

            Button {
              playback.next()
            } label: {
              Image(systemName: "forward.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                .frame(width: 32, height: 34)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
              L10n.t(.miniPlayerNextAccessibility, language: model.resolvedLanguage))
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
      }
      .clipShape(.rect(cornerRadius: 22, style: .continuous))
      .background {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        ZStack {
          shape.fill(.ultraThinMaterial)
          shape
            .fill(LuminousPalette.dockFill(scheme))
            .shadow(
              color: scheme == .dark ? Color.black.opacity(0.42) : Color.black.opacity(0.09),
              radius: 16, y: 6)
        }
      }
      .overlay {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .strokeBorder(
            LinearGradient(
              colors: [LuminousPalette.topSpecular(scheme), LuminousPalette.glassBorder(scheme)],
              startPoint: .top, endPoint: .bottom),
            lineWidth: 1)
      }
      .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
      .onTapGesture { showNowPlaying = true }
      .gesture(
        DragGesture(minimumDistance: 20).onEnded { v in
          if v.translation.height < -30 { showNowPlaying = true }
        })
    }
  }
}

private struct MiniPlayerProgressBar: View {
  @ObservedObject var clock: PlaybackClock

  private var progress: CGFloat {
    guard clock.durationMs > 0 else { return 0 }
    return CGFloat(min(1, max(0, Double(clock.positionMs) / Double(clock.durationMs))))
  }

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Color.clear
        Capsule()
          .fill(LuminousPalette.playGradient)
          .frame(width: max(2, geo.size.width * progress), height: 2.5)
          .shadow(color: LuminousPalette.coral.opacity(0.65), radius: 5, y: 0)
      }
    }
    .frame(height: 2.5)
  }
}

/// Compact frosted capsule pill used by the practice deck and toolbars.
struct PillLabel: View {
  @Environment(\.colorScheme) private var scheme
  let text: String
  var systemImage: String?
  var showPickMark = false
  var active = false
  var tint: Color = LuminousPalette.coral

  var body: some View {
    HStack(spacing: 5) {
      if showPickMark {
        PlayBrandPickMark(size: 12, showTriangle: false)
      } else if let systemImage {
        Image(systemName: systemImage)
          .font(.system(size: 11, weight: .semibold))
      }
      Text(text).lineLimit(1)
    }
    .font(.caption.weight(.semibold).monospacedDigit())
    .padding(.horizontal, 11)
    .padding(.vertical, 6)
    .background {
      Capsule().fill(
        active
          ? tint.opacity(scheme == .dark ? 0.24 : 0.16)
          : LuminousPalette.glassFill(scheme, strong: true))
    }
    .overlay {
      Capsule()
        .strokeBorder(
          active ? tint.opacity(0.40) : LuminousPalette.glassBorder(scheme),
          lineWidth: 1)
    }
    .foregroundStyle(
      active
        ? (tint == LuminousPalette.coral || tint == LuminousPalette.amber
          ? LuminousPalette.accentText(scheme) : tint)
        : LuminousPalette.inkSecondary(scheme))
  }
}

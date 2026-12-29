// 播放列表: Concept C Luminous Glass editorial header (ZERO top-bar action icons),
// 3 frosted filter pills (全部 / 练习列表 / 含段落书签), 2×2 collage glass cards wrapped
// in LuminousSwipeRow (Amber 重命名 + Crimson Glass 删除), floating orange-glass `+` FAB
// opening LuminousInputOverlay, and LuminousConfirmOverlay with preview chip (zero .alert).

import SwiftUI
import UniformTypeIdentifiers

enum PlaylistTab: String, CaseIterable, Identifiable {
  case all
  case practice
  case bookmarks
  var id: String { rawValue }

  func title(in lang: ResolvedLanguage) -> String {
    switch self {
    case .all: return L10n.t(.playlistTabAll, language: lang)
    case .practice: return L10n.t(.playlistTabPractice, language: lang)
    case .bookmarks: return L10n.t(.playlistTabBookmarks, language: lang)
    }
  }
}

/// `.m3u8` export for `ShareLink`.
struct M3U8Export: Transferable {
  let build: @Sendable () async -> URL?

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(exportedContentType: .m3uPlaylist) { item in
      guard let url = await item.build() else { throw CocoaError(.fileWriteUnknown) }
      return SentTransferredFile(url)
    }
  }
}

extension AppModel {
  func m3u8Export(playlistID: UUID) -> M3U8Export {
    let model = self
    return M3U8Export { await model.exportM3U8(playlistID: playlistID) }
  }

  func exportM3U8(playlistID: UUID) -> URL? {
    guard let p = playlists.first(where: { $0.id == playlistID }) else { return nil }
    return exportM3U8(p)
  }
}

struct M3U8ShareLink: View {
  @EnvironmentObject var model: AppModel
  let playlist: Playlist

  var body: some View {
    ShareLink(
      item: model.m3u8Export(playlistID: playlist.id),
      preview: SharePreview("\(playlist.name).m3u8")
    ) {
      Label(
        L10n.t(.playlistExportM3u8, language: model.resolvedLanguage),
        systemImage: "square.and.arrow.up")
    }
  }
}

struct PlaylistsView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var modals: LuminousModalPresenter
  @EnvironmentObject var swipeCoordinator: SwipeRowCoordinator
  @Environment(\.colorScheme) private var scheme

  @State private var tab: PlaylistTab = .all
  @State private var path: [UUID] = []
  @State private var editing: Track?

  private var bottomClearance: CGFloat {
    playback.currentTrack == nil ? 96 : 162
  }

  private var fabBottomPadding: CGFloat {
    playback.currentTrack == nil ? 80 : 146
  }

  var body: some View {
    let lang = model.resolvedLanguage
    NavigationStack(path: $path) {
      ZStack(alignment: .bottomTrailing) {
        LuminousBackdrop(style: .library)

        VStack(spacing: 0) {
          // ZERO top-bar action icons on Playlists!
          LuminousTopBar(title: L10n.t(.tabPlaylists, language: lang))

          SubTabChips(tabs: PlaylistTab.allCases, selection: $tab) { $0.title(in: lang) }
            .padding(.bottom, 6)

          // Switch directly (no UIPageViewController horizontal pan) so LuminousSwipeRow
          // left-swipe never competes with page swiping.
          ZStack {
            page(tab)
              .id(tab)
              .transition(.opacity)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .animation(.easeInOut(duration: 0.18), value: tab)
          .onChange(of: tab) { _, _ in swipeCoordinator.closeAll() }
        }

        if tab != .bookmarks {
          LuminousFloatingFAB(
            systemImage: "plus",
            accessibilityLabel: L10n.t(.playlistFabAccessibility, language: lang)
          ) {
            swipeCoordinator.closeAll()
            presentNewPlaylistModal()
          }
          .padding(.trailing, 18)
          .padding(.bottom, fabBottomPadding)
          .ignoresSafeArea(.keyboard, edges: .bottom)
        }
      }
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(for: UUID.self) { id in
        PlaylistDetailView(playlistID: id)
      }
      .sheet(item: $editing) { t in
        MetadataEditorView(track: t)
          .environment(\.appLanguage, lang)
          .environmentObject(model)
      }
    }
    .newPlaylistPromptHost()
  }

  private func presentNewPlaylistModal() {
    let lang = model.resolvedLanguage
    modals.presentInput(
      LuminousInputConfig(
        title: L10n.t(.playlistNewTitle, language: lang),
        subtitle: L10n.t(.playlistNewSubtitle, language: lang),
        placeholder: L10n.t(.playlistNewPlaceholder, language: lang),
        initialText: "",
        confirmTitle: L10n.t(.create, language: lang),
        toggleTitle: L10n.t(.playlistTogglePracticeTitle, language: lang),
        toggleSubtitle: L10n.t(.playlistTogglePracticeSubtitle, language: lang),
        initialToggle: tab == .practice
      ) { name, isPractice in
        guard let trimmed = name.nonBlank else { return }
        model.createPlaylist(name: trimmed, isPractice: isPractice)
        model.banner = L10n.f(.playlistCreatedBanner, language: lang, trimmed)
      }
    )
  }

  private func presentRenameModal(_ p: Playlist) {
    let lang = model.resolvedLanguage
    modals.presentInput(
      LuminousInputConfig(
        title: L10n.t(.playlistRenameTitle, language: lang),
        subtitle: L10n.t(.playlistRenameSubtitle, language: lang),
        placeholder: L10n.t(.playlistRenamePlaceholder, language: lang),
        initialText: p.name,
        confirmTitle: L10n.t(.save, language: lang)
      ) { name, _ in
        guard let trimmed = name.nonBlank else { return }
        model.renamePlaylist(p, to: trimmed)
        model.banner = L10n.f(.playlistRenamedBanner, language: lang, trimmed)
      }
    )
  }

  private func presentDeleteConfirm(_ p: Playlist, bookmarkCount: Int) {
    let lang = model.resolvedLanguage
    let sub =
      bookmarkCount > 0
      ? L10n.f(.playlistItemsWithBookmarks, language: lang, p.items.count, bookmarkCount)
      : L10n.f(.playlistItemsCount, language: lang, p.items.count)
    modals.presentConfirm(
      LuminousConfirmConfig(
        title: L10n.f(.playlistDeleteTitle, language: lang, p.name),
        message: L10n.t(.playlistDeleteMessage, language: lang),
        preview: LuminousModalItemPreview(
          title: p.name,
          subtitle: sub,
          systemImage: "music.note.list",
          isPractice: p.isPractice,
          badgeText: p.isPractice ? L10n.t(.badgePractice, language: lang) : nil),
        confirmTitle: L10n.t(.playlistDeleteButton, language: lang),
        cancelTitle: L10n.t(.cancel, language: lang),
        isDestructive: true
      ) {
        model.deletePlaylist(p)
        model.banner = L10n.f(.playlistDeletedBanner, language: lang, p.name)
      }
    )
  }

  private func presentRowActionSheet(_ p: Playlist, bookmarkCount: Int) {
    let lang = model.resolvedLanguage
    let sub =
      bookmarkCount > 0
      ? L10n.f(.playlistItemsWithBookmarks, language: lang, p.items.count, bookmarkCount)
      : L10n.f(.playlistItemsCount, language: lang, p.items.count)
    modals.presentActionSheet(
      LuminousActionSheetConfig(
        title: p.name,
        preview: LuminousModalItemPreview(
          title: p.name,
          subtitle: sub,
          systemImage: "music.note.list",
          isPractice: p.isPractice,
          badgeText: p.isPractice ? L10n.t(.badgePractice, language: lang) : nil),
        items: [
          LuminousActionSheetItem(
            title: L10n.t(
              p.isPractice ? .playlistSwitchToNormal : .playlistSetAsPractice, language: lang),
            subtitle: L10n.t(.playlistSwitchPracticeSubtitle, language: lang),
            useGuitarIcon: true
          ) {
            model.setPractice(p, !p.isPractice)
          },
          LuminousActionSheetItem(
            title: L10n.t(.rename, language: lang),
            systemImage: "pencil"
          ) {
            presentRenameModal(p)
          },
          LuminousActionSheetItem(
            title: L10n.t(.playlistDeleteButton, language: lang),
            subtitle: L10n.t(.playlistDeleteSubtitle, language: lang),
            systemImage: "trash",
            isDestructive: true
          ) {
            presentDeleteConfirm(p, bookmarkCount: bookmarkCount)
          },
        ]
      )
    )
  }

  @ViewBuilder
  private func page(_ t: PlaylistTab) -> some View {
    let lang = model.resolvedLanguage
    switch t {
    case .all, .practice:
      let lists = model.playlists.filter { t == .all || $0.isPractice }
      if lists.isEmpty {
        ScrollView {
          EmptyStateView(
            symbol: "music.note.list",
            useGuitarIcon: t == .practice,
            title: L10n.t(
              t == .practice ? .playlistEmptyPracticeTitle : .playlistEmptyAllTitle, language: lang),
            message: L10n.t(.playlistEmptyMessage, language: lang)
          )
          .padding(.horizontal, 16)
          .padding(.top, 16)
          .padding(.bottom, bottomClearance)
        }
        .scrollIndicators(.hidden)
      } else {
        let bookmarkCounts = Dictionary(
          uniqueKeysWithValues: model.bookmarkedTrackIDs.map {
            ($0, model.bookmarks(for: $0).count)
          })
        ScrollView {
          LazyVStack(spacing: 11) {
            ForEach(lists) { p in
              let bmCount = Set(p.items.map(\.trackID)).reduce(0) {
                $0 + (bookmarkCounts[$1] ?? 0)
              }
              LuminousSwipeRow(
                coordinator: swipeCoordinator,
                rowID: "pl-\(p.id.uuidString)",
                actions: [
                  LuminousSwipeAction(
                    id: "ren-\(p.id.uuidString)",
                    title: L10n.t(.swipeRename, language: lang),
                    systemImage: "pencil",
                    style: .amber
                  ) {
                    presentRenameModal(p)
                  },
                  LuminousSwipeAction(
                    id: "del-\(p.id.uuidString)",
                    title: L10n.t(.swipeDelete, language: lang),
                    systemImage: "trash",
                    style: .crimson
                  ) {
                    presentDeleteConfirm(p, bookmarkCount: bmCount)
                  },
                ]
              ) {
                HStack(spacing: 8) {
                  Button {
                    swipeCoordinator.closeAll()
                    path.append(p.id)
                  } label: {
                    HStack(spacing: 0) {
                      PlaylistRow(playlist: p, bookmarkCounts: bookmarkCounts)
                      Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)

                  Button {
                    swipeCoordinator.closeAll()
                    presentRowActionSheet(p, bookmarkCount: bmCount)
                  } label: {
                    Image(systemName: "ellipsis")
                      .font(.system(size: 14, weight: .semibold))
                      .foregroundStyle(LuminousPalette.inkMuted(scheme))
                      .frame(width: 34, height: 34)
                      .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel(L10n.t(.playlistMenuAccessibility, language: lang))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .luminousCard(cornerRadius: 20)
                .contextMenu {
                  Button {
                    model.setPractice(p, !p.isPractice)
                  } label: {
                    Label(
                      L10n.t(
                        p.isPractice ? .playlistSwitchToNormal : .playlistSetAsPractice,
                        language: lang),
                      systemImage: "guitars")
                  }
                  Button {
                    presentRenameModal(p)
                  } label: {
                    Label(L10n.t(.rename, language: lang), systemImage: "pencil")
                  }
                  M3U8ShareLink(playlist: p)
                  Divider()
                  Button(role: .destructive) {
                    presentDeleteConfirm(p, bookmarkCount: bmCount)
                  } label: {
                    Label(L10n.t(.playlistDeleteButton, language: lang), systemImage: "trash")
                  }
                }
              }
            }
          }
          .padding(.horizontal, 16)
          .padding(.top, 4)
          .padding(.bottom, bottomClearance)
        }
        .scrollIndicators(.hidden)
      }
    case .bookmarks:
      BookmarkedTracksPage(editing: $editing, bottomClearance: bottomClearance)
    }
  }
}

struct PlaylistRow: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.colorScheme) private var scheme
  let playlist: Playlist
  let bookmarkCounts: [String: Int]

  var body: some View {
    let tracks = model.tracks(in: playlist)
    let bookmarkCount = Set(playlist.items.map(\.trackID)).reduce(0) {
      $0 + (bookmarkCounts[$1] ?? 0)
    }
    let summaryChips = presetSummaryChips

    HStack(spacing: 12) {
      PlaylistCollageCover(
        urls: Self.coverURLs(tracks, model: model),
        seed: playlist.name,
        size: 64)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(playlist.name)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(LuminousPalette.inkPrimary(scheme))
            .lineLimit(1)
          if playlist.isPractice {
            BadgePill(
              text: L10n.t(.badgePractice, language: model.resolvedLanguage),
              tint: LuminousPalette.coral, showGuitar: true)
          }
        }
        Text(subtitle(bookmarkCount))
          .font(.caption.monospacedDigit())
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .lineLimit(1)
        if !summaryChips.isEmpty {
          HStack(spacing: 5) {
            ForEach(summaryChips, id: \.self) { chip in
              Text(chip)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                  Capsule().fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.20 : 0.13))
                )
                .foregroundStyle(LuminousPalette.accentText(scheme))
            }
          }
        }
      }
    }
  }

  private var presetSummaryChips: [String] {
    let lang = model.resolvedLanguage
    guard playlist.isPractice else { return [] }
    guard let first = playlist.items.compactMap(\.preset).first(where: { !$0.isNeutral }) else {
      return []
    }
    var out: [String] = []
    if abs(first.speed - 1) > 0.001 {
      out.append(String(format: "%.2fx", first.speed))
    }
    if abs(first.pitchSemitones) > 0.001 {
      out.append(L10n.f(.playlistChipSemitones, language: lang, first.pitchSemitones))
    }
    switch first.practiceLoopMode {
    case .section:
      out.append(L10n.t(.practiceLoopSectionShort, language: lang))
    case .track:
      out.append(L10n.t(.practiceLoopTrackShort, language: lang))
    case .off:
      break
    }
    return Array(out.prefix(3))
  }

  private func subtitle(_ bookmarks: Int) -> String {
    let lang = model.resolvedLanguage
    if bookmarks > 0 {
      return L10n.f(.playlistItemsWithBookmarks, language: lang, playlist.items.count, bookmarks)
    }
    if !playlist.isPractice {
      return L10n.f(.playlistItemsNormalSuffix, language: lang, playlist.items.count)
    }
    return L10n.f(.playlistItemsCount, language: lang, playlist.items.count)
  }

  static func coverURLs(_ tracks: [Track], model: AppModel) -> [URL] {
    var seen = Set<String>()
    var out: [URL] = []
    for t in tracks {
      guard let url = model.artworkURL(for: t), seen.insert(url.path).inserted else { continue }
      out.append(url)
      if out.count == 4 { break }
    }
    return out
  }
}

/// 2×2 artwork collage (4 covers when available; crisp geometric 2×2 editorial mosaic otherwise).
struct PlaylistCollageCover: View {
  let urls: [URL]
  var seed: String = "Playlist"
  var size: CGFloat = 64

  var body: some View {
    if urls.count >= 4 {
      let cell = (size - 2) / 2
      VStack(spacing: 2) {
        HStack(spacing: 2) {
          tile(urls[0], cell)
          tile(urls[1], cell)
        }
        HStack(spacing: 2) {
          tile(urls[2], cell)
          tile(urls[3], cell)
        }
      }
      .frame(width: size, height: size)
      .clipShape(.rect(cornerRadius: 15, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 15, style: .continuous)
          .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
      }
      .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
    } else if let first = urls.first {
      ArtworkView(url: first, size: size, symbol: "music.note.list", seed: seed, cornerRadius: 15)
    } else {
      let cell = (size - 2) / 2
      VStack(spacing: 2) {
        HStack(spacing: 2) {
          EditorialFallbackArtwork(seed: seed + "#0", size: cell)
          EditorialFallbackArtwork(seed: seed + "#1", size: cell)
        }
        HStack(spacing: 2) {
          EditorialFallbackArtwork(seed: seed + "#2", size: cell)
          EditorialFallbackArtwork(seed: seed + "#3", size: cell)
        }
      }
      .frame(width: size, height: size)
      .clipShape(.rect(cornerRadius: 15, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 15, style: .continuous)
          .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
      }
      .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
    }
  }

  private func tile(_ url: URL, _ cell: CGFloat) -> some View {
    ArtworkView(url: url, size: cell, symbol: "music.note", cornerRadius: 0)
      .clipShape(Rectangle())
  }
}

/// 含段落书签: tracks with saved A-B bookmarks; tap a chip to jump straight in.
struct BookmarkedTracksPage: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.colorScheme) private var scheme
  @Binding var editing: Track?
  var bottomClearance: CGFloat = 140

  var body: some View {
    let lang = model.resolvedLanguage
    let cueTracks = model.tracks.filter { model.bookmarkedTrackIDs.contains($0.id) }
    ScrollView {
      if cueTracks.isEmpty {
        EmptyStateView(
          symbol: "bookmark",
          title: L10n.t(.playlistBookmarksEmptyTitle, language: lang),
          message: L10n.t(.playlistBookmarksEmptyMessage, language: lang)
        )
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, bottomClearance)
      } else {
        LazyVStack(spacing: 11) {
          ForEach(cueTracks) { t in
            let marks = model.bookmarks(for: t.id)
            VStack(alignment: .leading, spacing: 10) {
              Button {
                model.play(cueTracks, from: t, practice: true)
              } label: {
                TrackRow(
                  track: t,
                  subtitleOverride: L10n.f(
                    .playlistTrackCuesCount, language: lang, t.displayArtist, marks.count))
              }
              .buttonStyle(.plain)

              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                  ForEach(marks) { bm in
                    Button {
                      jump(to: bm, in: t, list: cueTracks)
                    } label: {
                      HStack(spacing: 5) {
                        Image(systemName: "bookmark.fill")
                          .font(.system(size: 10, weight: .semibold))
                        Text(chipText(bm))
                          .font(.caption.weight(.semibold).monospacedDigit())
                      }
                      .foregroundStyle(LuminousPalette.accentText(scheme))
                      .padding(.horizontal, 11)
                      .padding(.vertical, 7)
                      .background {
                        Capsule()
                          .fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14))
                      }
                      .overlay {
                        Capsule()
                          .strokeBorder(LuminousPalette.coral.opacity(0.32), lineWidth: 0.75)
                      }
                    }
                    .buttonStyle(.plain)
                  }
                }
              }
            }
            .padding(13)
            .luminousCard(cornerRadius: 20)
            .contextMenu { TrackContextMenu(track: t, editing: $editing) }
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, bottomClearance)
      }
    }
    .scrollIndicators(.hidden)
  }

  private func jump(to bm: PracticeBookmark, in t: Track, list: [Track]) {
    let playback = model.playback
    if playback.currentTrack?.id != t.id || !playback.practiceModeActive {
      model.play(list, from: t, practice: true)
    }
    guard playback.currentTrack?.id == t.id, playback.errorMessage == nil else { return }
    playback.practice.activate(bm)
    if t.kind == .video {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
        if playback.currentTrack?.id == t.id, playback.errorMessage == nil {
          playback.practice.activate(bm)
        }
      }
    }
  }

  private func chipText(_ bm: PracticeBookmark) -> String {
    var s = bm.label + " " + PracticeMath.formatTimestamp(bm.aMs)
    if let b = bm.bMs { s += "–" + PracticeMath.formatTimestamp(b) }
    return s
  }
}

// MARK: - PlaylistDetailView (Luminous Glass + Swipe-to-Remove)

struct PlaylistDetailView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var modals: LuminousModalPresenter
  @EnvironmentObject var swipeCoordinator: SwipeRowCoordinator
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme

  let playlistID: UUID
  @State private var adding = false
  @State private var editing: Track?

  private var playlist: Playlist? { model.playlists.first { $0.id == playlistID } }

  var body: some View {
    ZStack {
      LuminousBackdrop(style: .library)
      if let p = playlist {
        content(p)
      } else {
        EmptyStateView(
          symbol: "music.note.list",
          title: L10n.t(.playlistDeletedEmptyTitle, language: model.resolvedLanguage), message: ""
        )
        .padding(24)
      }
    }
  }

  private func content(_ p: Playlist) -> some View {
    let lang = model.resolvedLanguage
    let tracks = model.tracks(in: p)
    let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    return ScrollView {
      LazyVStack(spacing: 11) {
        // Hero card
        VStack(spacing: 14) {
          HStack(spacing: 14) {
            PlaylistCollageCover(
              urls: PlaylistRow.coverURLs(tracks, model: model),
              seed: p.name,
              size: 76)
            VStack(alignment: .leading, spacing: 5) {
              Text(p.name)
                .font(.title3.weight(.bold))
                .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                .lineLimit(2)
              Text(
                L10n.f(
                  p.isPractice ? .playlistItemsPracticeSuffix : .playlistItemsCount,
                  language: lang, p.items.count)
              )
              .font(.caption.monospacedDigit())
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
            }
            Spacer(minLength: 0)
          }

          // Practice playlist mode toggle row
          Button {
            model.setPractice(p, !p.isPractice)
          } label: {
            HStack(spacing: 10) {
              ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .fill(
                    p.isPractice
                      ? LuminousPalette.coral.opacity(0.20)
                      : LuminousPalette.pillMuted(scheme))
                GuitarVectorIcon(size: 16)
                  .foregroundStyle(
                    p.isPractice
                      ? LuminousPalette.accentText(scheme)
                      : LuminousPalette.inkMuted(scheme))
              }
              .frame(width: 34, height: 34)
              VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t(.playlistDetailPracticeModeTitle, language: lang))
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                Text(L10n.t(.playlistDetailPracticeModeSubtitle, language: lang))
                  .font(.caption2)
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
              }
              Spacer()
              LuminousTogglePill(isOn: p.isPractice)
            }
            .padding(10)
            .background {
              RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(LuminousPalette.pillMuted(scheme))
            }
          }
          .buttonStyle(.plain)

          HStack(spacing: 10) {
            if let first = p.items.first(where: { byID[$0.trackID] != nil }) {
              Button {
                model.playback.play(playlist: p, itemID: first.id, tracks: tracks)
              } label: {
                Label(L10n.t(.albumPlayAll, language: lang), systemImage: "play.fill")
                  .font(.subheadline.weight(.bold))
                  .foregroundStyle(.white)
                  .frame(maxWidth: .infinity)
                  .frame(height: 44)
                  .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                      .fill(LuminousPalette.playGradient))
              }
              .buttonStyle(.plain)
            }

            Button {
              adding = true
            } label: {
              Label(L10n.t(.playlistDetailAddTracks, language: lang), systemImage: "plus")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(LuminousPalette.accentText(scheme))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background {
                  RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.20 : 0.14))
                }
                .overlay {
                  RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(LuminousPalette.coral.opacity(0.32), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
          }
        }
        .padding(16)
        .luminousCard(cornerRadius: 22)

        if p.items.isEmpty {
          EmptyStateView(
            symbol: "music.note.list",
            title: L10n.t(.playlistDetailEmptyTitle, language: lang),
            message: L10n.t(.playlistDetailEmptyMessage, language: lang)
          )
        } else {
          ForEach(Array(p.items.enumerated()), id: \.element.id) { idx, item in
            if let t = byID[item.trackID] {
              LuminousSwipeRow(
                coordinator: swipeCoordinator,
                rowID: "plitem-\(item.id.uuidString)",
                actions: [
                  LuminousSwipeAction(
                    id: "edit-\(item.id.uuidString)",
                    title: L10n.t(.swipeTags, language: lang),
                    systemImage: "square.and.pencil",
                    style: .indigo
                  ) {
                    editing = t
                  },
                  LuminousSwipeAction(
                    id: "rm-\(item.id.uuidString)",
                    title: L10n.t(.swipeRemove, language: lang),
                    systemImage: "trash",
                    style: .crimson
                  ) {
                    model.removeItems(IndexSet(integer: idx), from: p)
                    model.banner = L10n.f(
                      .playlistDetailRemovedTrackBanner, language: lang, t.displayTitle)
                  },
                ]
              ) {
                HStack(spacing: 8) {
                  Button {
                    swipeCoordinator.closeAll()
                    model.playback.play(playlist: p, itemID: item.id, tracks: tracks)
                  } label: {
                    VStack(alignment: .leading, spacing: 5) {
                      TrackRow(track: t)
                      if p.isPractice, let preset = item.preset, !preset.isNeutral {
                        PresetBadges(preset: preset)
                      }
                    }
                  }
                  .buttonStyle(.plain)

                  Button {
                    swipeCoordinator.closeAll()
                    presentItemSheet(p, item: item, track: t, index: idx)
                  } label: {
                    Image(systemName: "ellipsis")
                      .font(.caption.weight(.semibold))
                      .foregroundStyle(LuminousPalette.inkMuted(scheme))
                      .frame(width: 32, height: 34)
                      .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel(L10n.t(.playlistItemMenuAccessibility, language: lang))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .luminousCard(cornerRadius: 16)
              }
            } else {
              HStack {
                Label(
                  L10n.t(.playlistDetailMissingFile, language: lang),
                  systemImage: "externaldrive.badge.xmark"
                )
                .font(.footnote)
                .foregroundStyle(LuminousPalette.inkMuted(scheme))
                Spacer()
                Button(L10n.t(.remove, language: lang)) {
                  model.removeItems(IndexSet(integer: idx), from: p)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(LuminousPalette.crimson)
              }
              .padding(12)
              .luminousCard(cornerRadius: 16)
            }
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 8)
      .padding(.bottom, playback.currentTrack == nil ? 96 : 162)
    }
    .scrollIndicators(.hidden)
    .navigationTitle(p.name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        M3U8ShareLink(playlist: p)
          .labelStyle(.iconOnly)
        Button {
          presentDetailMenu(p)
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(L10n.t(.playlistMenuAccessibility, language: lang))
      }
    }
    .sheet(isPresented: $adding) {
      TrackPickerView(playlist: p)
        .environment(\.appLanguage, lang)
        .environmentObject(model)
    }
    .sheet(item: $editing) { t in
      MetadataEditorView(track: t)
        .environment(\.appLanguage, lang)
        .environmentObject(model)
    }
  }

  private func presentDetailMenu(_ p: Playlist) {
    let lang = model.resolvedLanguage
    modals.presentActionSheet(
      LuminousActionSheetConfig(
        title: p.name,
        subtitle: L10n.f(.playlistItemsCount, language: lang, p.items.count),
        items: [
          LuminousActionSheetItem(
            title: L10n.t(.playlistDetailAddTracksMenu, language: lang), systemImage: "plus"
          ) {
            adding = true
          },
          LuminousActionSheetItem(
            title: L10n.t(.rename, language: lang), systemImage: "pencil"
          ) {
            modals.presentInput(
              LuminousInputConfig(
                title: L10n.t(.playlistRenameTitle, language: lang),
                placeholder: L10n.t(.playlistRenamePlaceholder, language: lang),
                initialText: p.name,
                confirmTitle: L10n.t(.save, language: lang)
              ) { name, _ in
                guard let trimmed = name.nonBlank else { return }
                model.renamePlaylist(p, to: trimmed)
              }
            )
          },
          LuminousActionSheetItem(
            title: L10n.t(.playlistDeleteButton, language: lang),
            subtitle: L10n.t(.playlistDeleteMessage, language: lang),
            systemImage: "trash",
            isDestructive: true
          ) {
            modals.presentConfirm(
              LuminousConfirmConfig(
                title: L10n.f(.playlistDeleteTitle, language: lang, p.name),
                message: L10n.t(.playlistDeleteMessage, language: lang),
                preview: LuminousModalItemPreview(
                  title: p.name,
                  subtitle: L10n.f(.playlistItemsCount, language: lang, p.items.count),
                  systemImage: "music.note.list",
                  isPractice: p.isPractice,
                  badgeText: p.isPractice ? L10n.t(.badgePractice, language: lang) : nil),
                confirmTitle: L10n.t(.playlistDeleteButton, language: lang),
                cancelTitle: L10n.t(.cancel, language: lang),
                isDestructive: true
              ) {
                model.deletePlaylist(p)
                dismiss()
              }
            )
          },
        ]
      )
    )
  }

  private func presentItemSheet(
    _ p: Playlist, item: PlaylistItem, track t: Track, index idx: Int
  ) {
    let lang = model.resolvedLanguage
    var items: [LuminousActionSheetItem] = [
      LuminousActionSheetItem(
        title: L10n.t(.playlistDetailMoveUp, language: lang), systemImage: "arrow.up",
        isDisabled: idx == 0
      ) {
        model.moveItems(IndexSet(integer: idx), to: idx - 1, in: p)
      },
      LuminousActionSheetItem(
        title: L10n.t(.playlistDetailMoveDown, language: lang), systemImage: "arrow.down",
        isDisabled: idx >= p.items.count - 1
      ) {
        model.moveItems(IndexSet(integer: idx), to: idx + 2, in: p)
      },
    ]
    if p.isPractice && item.preset != nil {
      items.append(
        LuminousActionSheetItem(
          title: L10n.t(.playlistDetailResetPreset, language: lang),
          systemImage: "arrow.counterclockwise"
        ) {
          model.setItemPreset(nil, item: item, in: p)
        }
      )
    }
    items.append(
      LuminousActionSheetItem(
        title: L10n.t(.trackMenuEditTags, language: lang), systemImage: "square.and.pencil"
      ) {
        editing = t
      }
    )
    items.append(
      LuminousActionSheetItem(
        title: L10n.t(.playlistDetailRemoveFromList, language: lang), systemImage: "minus.circle",
        isDestructive: true
      ) {
        model.removeItems(IndexSet(integer: idx), from: p)
      }
    )
    modals.presentActionSheet(
      LuminousActionSheetConfig(
        title: t.displayTitle,
        subtitle: t.displayArtist,
        items: items))
  }
}

struct PresetBadges: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.appLanguage) private var lang
  let preset: PracticePreset

  var body: some View {
    HStack(spacing: 5) {
      if abs(preset.speed - 1) > 0.001 { badge(String(format: "%.2fx", preset.speed)) }
      if abs(preset.pitchSemitones) > 0.001 {
        badge(L10n.f(.playlistChipSemitones, language: lang, preset.pitchSemitones))
      }
      switch preset.practiceLoopMode {
      case .section:
        badge(L10n.t(.practiceLoopSectionShort, language: lang))
      case .track:
        badge(L10n.t(.practiceLoopTrackShort, language: lang))
      case .off:
        EmptyView()
      }
      if preset.targetRepeats > 0 { badge("×\(preset.targetRepeats)") }
    }
    .padding(.leading, 58)
  }

  private func badge(_ s: String) -> some View {
    Text(s)
      .font(.system(size: 10, weight: .semibold, design: .monospaced))
      .padding(.horizontal, 6.5)
      .padding(.vertical, 2)
      .background(Capsule().fill(LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)))
      .foregroundStyle(LuminousPalette.accentText(scheme))
  }
}

// MARK: - TrackPickerView

struct TrackPickerView: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  let playlist: Playlist
  @State private var query = ""
  @State private var selected: Set<String> = []

  var body: some View {
    let lang = model.resolvedLanguage
    let matches = LibraryIndex.search(model.tracks, query: query)
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)
        VStack(spacing: 10) {
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
            TextField(L10n.t(.trackPickerPlaceholder, language: lang), text: $query)
              .font(.subheadline)
            if !query.isEmpty {
              Button {
                query = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.horizontal, 12)
          .frame(height: 42)
          .luminousCard(cornerRadius: 14)
          .padding(.horizontal, 16)
          .padding(.top, 8)

          ScrollView {
            LazyVStack(spacing: 9) {
              ForEach(matches) { t in
                let isSelected = selected.contains(t.id)
                Button {
                  if isSelected { selected.remove(t.id) } else { selected.insert(t.id) }
                } label: {
                  HStack(spacing: 10) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                      .font(.title3)
                      .foregroundStyle(
                        isSelected
                          ? LuminousPalette.coral
                          : LuminousPalette.inkMuted(scheme))
                    TrackRow(track: t)
                  }
                  .padding(.horizontal, 12)
                  .padding(.vertical, 10)
                  .luminousCard(cornerRadius: 16)
                  .overlay {
                    if isSelected {
                      RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(LuminousPalette.coral.opacity(0.45), lineWidth: 1.5)
                    }
                  }
                }
                .buttonStyle(.plain)
              }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
          }
        }
      }
      .navigationTitle(L10n.t(.trackPickerTitle, language: lang))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.t(.cancel, language: lang)) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.f(.trackPickerAddCount, language: lang, selected.count)) {
            let picked = model.tracks.filter { selected.contains($0.id) }
            model.add(picked, to: playlist)
            dismiss()
          }
          .fontWeight(.bold)
          .disabled(selected.isEmpty)
        }
      }
    }
  }
}

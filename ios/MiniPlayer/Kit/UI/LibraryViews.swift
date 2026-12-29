// 媒体库: Concept C Luminous Glass editorial top bar (ONLY Play pick+title + Settings gear),
// 4 frosted filter pills (文件夹 / 专辑 / 歌手 / 视频) synced with swipeable pages,
// custom ScrollView + LazyVStack cards wrapped in LuminousSwipeRow (zero stock List),
// and Luminous Glass action sheets / confirmation modals (zero stock .alert).

import Combine
import SwiftUI
import UniformTypeIdentifiers

enum LibraryTab: String, CaseIterable, Identifiable {
  case folders
  case albums
  case artists
  case videos
  var id: String { rawValue }

  func title(in lang: ResolvedLanguage) -> String {
    switch self {
    case .folders: return L10n.t(.libraryTabFolders, language: lang)
    case .albums: return L10n.t(.libraryTabAlbums, language: lang)
    case .artists: return L10n.t(.libraryTabArtists, language: lang)
    case .videos: return L10n.t(.libraryTabVideos, language: lang)
    }
  }
}

/// A folder opened in the hierarchical browser ("" path = the root itself).
struct FolderLocation: Hashable {
  var rootID: String
  var path: String
}

/// Tracks handed to the batch metadata editor (批量编辑标签).
struct TrackBatch: Identifiable {
  let id = UUID()
  let tracks: [Track]
}

// MARK: - Derived library cache

@MainActor
final class LibraryDerived: ObservableObject {
  struct Output: Sendable {
    var albums: [AlbumGroup] = []
    var artists: [ArtistGroup] = []
    var videos: [Track] = []
    var folderGroups: [FolderGroup] = []
    var rootCounts: [String: Int] = [:]
    var albumsByID: [String: AlbumGroup] = [:]
    var artistsByID: [String: ArtistGroup] = [:]
  }

  @Published private(set) var out = Output()
  @Published private(set) var isReady = false
  private var tracks: [Track] = []
  private var rules: [String: FolderRule] = [:]
  private var query = ""
  private var task: Task<Void, Never>?

  func update(tracks: [Track]) {
    self.tracks = tracks
    schedule(debounce: false)
  }

  func update(rules: [String: FolderRule]) {
    self.rules = rules
    schedule(debounce: false)
  }

  func update(query: String) {
    guard query != self.query else { return }
    self.query = query
    schedule(debounce: true)
  }

  private func schedule(debounce: Bool) {
    task?.cancel()
    let t = tracks
    let r = rules
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    task = Task { [weak self] in
      if debounce {
        try? await Task.sleep(nanoseconds: 200_000_000)
        if Task.isCancelled { return }
      }
      let result = await Task.detached(priority: .userInitiated) {
        LibraryDerived.compute(tracks: t, rules: r, query: q)
      }.value
      guard !Task.isCancelled, let self else { return }
      self.out = result
      self.isReady = true
    }
  }

  nonisolated static func compute(tracks: [Track], rules: [String: FolderRule], query: String)
    -> Output
  {
    var o = Output()
    let grouped = LibraryIndex.filterAutoGrouped(tracks, folderRules: rules)
    let allAlbums = LibraryIndex.albums(grouped)
    let allArtists = LibraryIndex.artists(grouped)
    let allVideos = LibraryIndex.videos(grouped)
    o.albumsByID = Dictionary(allAlbums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    o.artistsByID = Dictionary(allArtists.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var counts: [String: Int] = [:]
    for t in tracks { counts[t.location.rootID, default: 0] += 1 }
    o.rootCounts = counts
    if query.isEmpty {
      o.albums = allAlbums
      o.artists = allArtists
      o.videos = allVideos
      o.folderGroups = LibraryIndex.folders(tracks)
    } else {
      o.albums = allAlbums.filter {
        $0.title.localizedCaseInsensitiveContains(query)
          || $0.albumArtist.localizedCaseInsensitiveContains(query)
      }
      o.artists = allArtists.filter { $0.name.localizedCaseInsensitiveContains(query) }
      o.videos = LibraryIndex.search(allVideos, query: query)
      o.folderGroups = LibraryIndex.folders(LibraryIndex.search(tracks, query: query))
    }
    return o
  }
}

// MARK: - Batch jobs & new-playlist prompt (Luminous Glass Modal)

@MainActor
enum BatchJobs {
  static var task: Task<Void, Never>?

  static func autoMatch(_ model: AppModel, _ tracks: [Track]) {
    guard model.batchProgress == nil, !tracks.isEmpty else { return }
    task = Task { await model.batchAutoMatch(tracks) }
  }

  static func cancel() {
    task?.cancel()
    task = nil
  }
}

struct NewPlaylistRequest: Identifiable {
  let id = UUID()
  let tracks: [Track]
  let isPractice: Bool
}

extension EnvironmentValues {
  @Entry var requestNewPlaylist: ((NewPlaylistRequest) -> Void)? = nil
}

/// Hosts the Luminous Glass input modal for `NewPlaylistRequest`s raised by descendants.
struct NewPlaylistPromptHost: ViewModifier {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var modals: LuminousModalPresenter

  func body(content: Content) -> some View {
    let handler: (NewPlaylistRequest) -> Void = { r in
      let lang = model.resolvedLanguage
      let suggested = r.tracks.count == 1 ? r.tracks[0].displayTitle : ""
      modals.presentInput(
        LuminousInputConfig(
          title: L10n.t(
            r.isPractice ? .newPracticePlaylistAction : .newPlaylistAction, language: lang),
          subtitle: L10n.f(
            r.isPractice
              ? .playlistNewWithFilesPracticeSubtitle : .playlistNewWithFilesSubtitle,
            language: lang, r.tracks.count),
          placeholder: L10n.t(.playlistNewPlaceholder, language: lang),
          initialText: suggested,
          confirmTitle: L10n.t(.create, language: lang),
          toggleTitle: L10n.t(.playlistTogglePracticeTitle, language: lang),
          toggleSubtitle: L10n.t(.playlistTogglePracticeSubtitle, language: lang),
          initialToggle: r.isPractice
        ) { name, isPractice in
          guard let n = name.nonBlank else { return }
          let p = model.createPlaylist(name: n, isPractice: isPractice)
          model.add(r.tracks, to: p)
        }
      )
    }
    return content.environment(\.requestNewPlaylist, handler)
  }
}

extension View {
  func newPlaylistPromptHost() -> some View { modifier(NewPlaylistPromptHost()) }
}

// MARK: - LibraryView

struct LibraryView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var swipeCoordinator: SwipeRowCoordinator
  @StateObject private var derived = LibraryDerived()
  @State private var tab: LibraryTab = .folders
  @State private var importing = false
  @State private var editing: Track?
  @State private var batch: TrackBatch?
  @State private var folderLocation: FolderLocation?

  var body: some View {
    let lang = model.resolvedLanguage
    NavigationStack {
      ZStack {
        LuminousBackdrop(style: .library)

        VStack(spacing: 0) {
          // Top bar: ONLY Play brand pick+title on left + Settings gear glass button on right.
          LuminousTopBar(title: "Play", showBrandPick: true) {
            LuminousGlassIconButton(
              systemImage: "gearshape",
              size: 38,
              iconSize: 16,
              accessibilityLabel: L10n.t(.librarySettingsAccessibility, language: lang)
            ) {
              swipeCoordinator.closeAll()
              model.showSettings = true
            }
          }

          SubTabChips(tabs: LibraryTab.allCases, selection: $tab) { $0.title(in: lang) }
            .padding(.bottom, 6)

          BatchProgressStrip()

          if model.isScanning && model.batchProgress == nil {
            ProgressView()
              .progressViewStyle(.linear)
              .tint(LuminousPalette.coral)
              .padding(.horizontal, 18)
              .padding(.bottom, 6)
          }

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
      }
      .toolbar(.hidden, for: .navigationBar)
      .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
        if case .success(let url) = result {
          Task { await model.addFolder(url) }
        }
      }
      .sheet(item: $editing) { t in
        MetadataEditorView(track: t)
          .environment(\.appLanguage, lang)
          .environmentObject(model)
      }
      .sheet(item: $batch) { b in
        MetadataEditorView(tracks: b.tracks)
          .environment(\.appLanguage, lang)
          .environmentObject(model)
      }
      .overlay {
        if model.isScanning && model.tracks.isEmpty {
          VStack(spacing: 10) {
            ProgressView().tint(LuminousPalette.coral)
            Text(L10n.t(.libraryScanning, language: lang)).font(.footnote.weight(.medium))
          }
          .padding(20)
          .luminousCard(cornerRadius: 20, strong: true)
        }
      }
    }
    .environmentObject(derived)
    .newPlaylistPromptHost()
    .onReceive(model.$tracks) { derived.update(tracks: $0) }
    .onReceive(model.$folderRules) { derived.update(rules: $0) }
  }

  private var bottomScrollClearance: CGFloat {
    playback.currentTrack == nil ? 96 : 162
  }

  @ViewBuilder
  private func page(_ t: LibraryTab) -> some View {
    let lang = model.resolvedLanguage
    switch t {
    case .folders:
      FoldersPage(
        location: $folderLocation,
        editing: $editing,
        batch: $batch,
        bottomClearance: bottomScrollClearance,
        onAddFolder: { importing = true })
    case .albums:
      AlbumGridView(
        albums: derived.out.albums,
        isReady: derived.isReady,
        bottomClearance: bottomScrollClearance)
    case .artists:
      ArtistListView(
        artists: derived.out.artists,
        isReady: derived.isReady,
        bottomClearance: bottomScrollClearance)
    case .videos:
      TrackListView(
        tracks: derived.out.videos,
        editing: $editing,
        emptyTitle: L10n.t(.libraryEmptyVideosTitle, language: lang),
        emptySymbol: "film",
        bottomClearance: bottomScrollClearance)
    }
  }
}

// MARK: - Shared Frosted Filter Chips & Badges

/// Pure-text single-select frosted glass pills (zero emojis), horizontally scrollable.
struct SubTabChips<Tab: Hashable>: View {
  @Environment(\.colorScheme) private var scheme
  let tabs: [Tab]
  @Binding var selection: Tab
  let label: (Tab) -> String

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(tabs, id: \.self) { s in
          let isActive = selection == s
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
              selection = s
            }
          } label: {
            Text(label(s))
              .font(.subheadline.weight(isActive ? .bold : .semibold))
              .padding(.horizontal, 16)
              .padding(.vertical, 8)
              .background {
                if isActive {
                  Capsule().fill(LuminousPalette.playGradient)
                } else {
                  ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(LuminousPalette.glassFill(scheme))
                  }
                }
              }
              .overlay {
                Capsule()
                  .strokeBorder(
                    isActive
                      ? Color.white.opacity(0.32)
                      : LuminousPalette.glassBorder(scheme),
                    lineWidth: 1)
              }
              .foregroundStyle(isActive ? Color.white : LuminousPalette.inkSecondary(scheme))
              .shadow(
                color: isActive
                  ? LuminousPalette.coral.opacity(0.34)
                  : LuminousPalette.cardShadow(scheme).opacity(0.6),
                radius: isActive ? 10 : 4,
                y: isActive ? 4 : 2
              )
              .contentShape(Capsule())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(isActive ? .isSelected : [])
        }
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 4)
    }
  }
}

/// 批量补全 progress strip with cancel button.
struct BatchProgressStrip: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let lang = model.resolvedLanguage
    if let p = model.batchProgress {
      HStack(spacing: 10) {
        ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
          .tint(LuminousPalette.coral)
        Text(L10n.f(.libraryBatchProgress, language: lang, p.done, p.total))
          .font(.caption.weight(.semibold).monospacedDigit())
          .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        Button(L10n.t(.cancel, language: lang)) { BatchJobs.cancel() }
          .font(.caption.weight(.bold))
          .foregroundStyle(LuminousPalette.accentText(scheme))
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .luminousCard(cornerRadius: 14)
      .padding(.horizontal, 18)
      .padding(.bottom, 6)
    }
  }
}

/// Small rounded frosted pill (练习 / 练习文件夹 / 不自动归类 / 未挂载).
struct BadgePill: View {
  @Environment(\.colorScheme) private var scheme
  let text: String
  var tint: Color = LuminousPalette.coral
  var showGuitar = false

  var body: some View {
    HStack(spacing: 3) {
      if showGuitar {
        GuitarVectorIcon(size: 10, lineWidth: 2.1)
      }
      Text(text)
        .font(.system(size: 10, weight: .bold))
        .lineLimit(1)
        .fixedSize()
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 2.5)
    .background {
      Capsule()
        .fill(
          tint == .secondary
            ? LuminousPalette.pillMuted(scheme)
            : tint.opacity(scheme == .dark ? 0.22 : 0.14))
    }
    .overlay {
      Capsule()
        .strokeBorder(
          tint == .secondary ? LuminousPalette.glassBorder(scheme) : tint.opacity(0.28),
          lineWidth: 0.75)
    }
    .foregroundStyle(
      tint == .secondary
        ? LuminousPalette.inkMuted(scheme)
        : (tint == LuminousPalette.coral || tint == LuminousPalette.amber
          ? LuminousPalette.accentText(scheme) : tint))
  }
}

struct FolderBadges: View {
  @Environment(\.appLanguage) private var lang
  let rule: FolderRule
  var offline = false
  var verbosePractice = false

  var body: some View {
    if rule.isPracticeFolder {
      BadgePill(
        text: L10n.t(verbosePractice ? .badgePracticeFolder : .badgePractice, language: lang),
        tint: LuminousPalette.coral,
        showGuitar: true)
    }
    if rule.isExcludedFromAutoGrouping {
      BadgePill(text: L10n.t(.badgeExcludedFromGrouping, language: lang), tint: .secondary)
    }
    if offline {
      BadgePill(text: L10n.t(.badgeOffline, language: lang), tint: LuminousPalette.crimson)
    }
  }
}

/// Add-to-playlist submenu with lazy track resolution.
struct PlaylistPickerMenu: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.requestNewPlaylist) private var requestNewPlaylist
  let title: String
  var systemImage = "text.badge.plus"
  let count: Int
  let tracks: () -> [Track]

  init(
    title: String, systemImage: String = "text.badge.plus", count: Int,
    tracks: @escaping () -> [Track]
  ) {
    self.title = title
    self.systemImage = systemImage
    self.count = count
    self.tracks = tracks
  }

  init(title: String, systemImage: String = "text.badge.plus", tracks list: [Track]) {
    self.init(title: title, systemImage: systemImage, count: list.count, tracks: { list })
  }

  var body: some View {
    let lang = model.resolvedLanguage
    Menu {
      ForEach(model.playlists) { p in
        Button {
          model.add(tracks(), to: p)
        } label: {
          Label(p.name, systemImage: p.isPractice ? "guitars" : "music.note.list")
        }
      }
      Divider()
      Button {
        create(practice: false)
      } label: {
        Label(L10n.t(.newPlaylistEllipsis, language: lang), systemImage: "plus")
      }
      Button {
        create(practice: true)
      } label: {
        Label(L10n.t(.newPracticePlaylistEllipsis, language: lang), systemImage: "guitars")
      }
    } label: {
      Label(title, systemImage: systemImage)
    }
    .disabled(count == 0)
  }

  private func create(practice: Bool) {
    let list = tracks()
    guard !list.isEmpty else { return }
    if let requestNewPlaylist {
      requestNewPlaylist(NewPlaylistRequest(tracks: list, isPractice: practice))
    } else {
      let lang = model.resolvedLanguage
      let name =
        list.count == 1
        ? list[0].displayTitle : L10n.f(.filesCountShort, language: lang, list.count)
      let p = model.createPlaylist(
        name: practice ? L10n.f(.practicePlaylistPrefix, language: lang, name) : name,
        isPractice: practice)
      model.add(list, to: p)
    }
  }
}

// MARK: - Folder Action Sheet Builder

@MainActor
enum FolderActionSheetBuilder {
  static func present(
    modals: LuminousModalPresenter,
    model: AppModel,
    title: String,
    rootID: String,
    path: String,
    trackCount: Int,
    root: LibraryRoot?,
    onBatchEdit: @escaping ([Track]) -> Void,
    onRequestAddToPlaylist: @escaping ([Track]) -> Void,
    onRemoveRoot: ((LibraryRoot) -> Void)?
  ) {
    let lang = model.resolvedLanguage
    let direct = model.folderRule(rootID: rootID, path: path)
    let effective = model.effectiveFolderRule(rootID: rootID, path: path)
    let allTracks = {
      LibraryIndex.browseFolder(model.tracks, rootID: rootID, path: path).allTracks
    }

    var items: [LuminousActionSheetItem] = []

    items.append(
      LuminousActionSheetItem(
        title: L10n.t(
          direct.isPracticeFolder ? .folderActionUnsetPractice : .folderActionSetPractice,
          language: lang),
        subtitle: L10n.t(
          effective.isPracticeFolder && !direct.isPracticeFolder
            ? .folderActionPracticeInheritedSubtitle : .folderActionPracticeSubtitle,
          language: lang),
        useGuitarIcon: true
      ) {
        model.setFolderPractice(rootID: rootID, path: path, enabled: !direct.isPracticeFolder)
      }
    )

    items.append(
      LuminousActionSheetItem(
        title: L10n.t(
          direct.isExcludedFromAutoGrouping ? .folderActionUnsetExclude : .folderActionSetExclude,
          language: lang),
        subtitle: L10n.t(.folderActionExcludeSubtitle, language: lang),
        systemImage: "rectangle.stack.badge.minus"
      ) {
        model.setFolderExclude(
          rootID: rootID, path: path, enabled: !direct.isExcludedFromAutoGrouping)
      }
    )

    items.append(
      LuminousActionSheetItem(
        title: L10n.t(.folderActionAddAllToPlaylist, language: lang),
        subtitle: trackCount > 0
          ? L10n.f(.folderActionAddAllSubtitle, language: lang, trackCount)
          : L10n.t(.folderActionEmptySubtitle, language: lang),
        systemImage: "text.badge.plus",
        isDisabled: trackCount == 0
      ) {
        onRequestAddToPlaylist(allTracks())
      }
    )

    if let p = model.batchProgress {
      items.append(
        LuminousActionSheetItem(
          title: L10n.f(.folderActionCancelBatch, language: lang, p.done, p.total),
          systemImage: "xmark.circle"
        ) {
          BatchJobs.cancel()
        }
      )
    } else {
      items.append(
        LuminousActionSheetItem(
          title: L10n.t(.folderActionBatchAutoMatch, language: lang),
          subtitle: L10n.t(.folderActionBatchAutoMatchSubtitle, language: lang),
          systemImage: "wand.and.stars",
          isDisabled: trackCount == 0
        ) {
          BatchJobs.autoMatch(model, allTracks())
        }
      )
    }

    items.append(
      LuminousActionSheetItem(
        title: L10n.t(.folderActionBatchEdit, language: lang),
        systemImage: "square.and.pencil",
        isDisabled: trackCount == 0
      ) {
        onBatchEdit(allTracks())
      }
    )

    if let root {
      items.append(
        LuminousActionSheetItem(
          title: L10n.t(.folderActionRescanRoot, language: lang),
          systemImage: "arrow.clockwise",
          isDisabled: model.isScanning
        ) {
          Task { await model.rescanRoot(root) }
        }
      )
      if root.id != LibraryRoot.documentsID, let onRemoveRoot {
        items.append(
          LuminousActionSheetItem(
            title: L10n.t(.folderActionRemoveRoot, language: lang),
            subtitle: L10n.t(.folderActionRemoveRootSubtitle, language: lang),
            systemImage: "folder.badge.minus",
            isDestructive: true
          ) {
            onRemoveRoot(root)
          }
        )
      }
    }

    modals.presentActionSheet(
      LuminousActionSheetConfig(
        title: title,
        preview: LuminousModalItemPreview(
          title: title,
          subtitle: L10n.f(.mediaCount, language: lang, trackCount),
          systemImage: "folder.fill",
          isPractice: effective.isPracticeFolder,
          badgeText: effective.isPracticeFolder ? L10n.t(.badgePractice, language: lang) : nil),
        items: items
      )
    )
  }

  static func presentPlaylistPickerSheet(
    modals: LuminousModalPresenter,
    model: AppModel,
    tracks: [Track],
    requestNewPlaylist: ((NewPlaylistRequest) -> Void)?
  ) {
    guard !tracks.isEmpty else { return }
    let lang = model.resolvedLanguage
    var items: [LuminousActionSheetItem] = model.playlists.map { p in
      LuminousActionSheetItem(
        title: p.name,
        subtitle: L10n.f(
          p.isPractice ? .playlistItemsPracticeSuffix : .playlistItemsCount,
          language: lang, p.items.count),
        systemImage: "music.note.list",
        useGuitarIcon: p.isPractice
      ) {
        model.add(tracks, to: p)
      }
    }
    items.append(
      LuminousActionSheetItem(
        title: L10n.t(.newPlaylistEllipsis, language: lang),
        systemImage: "plus"
      ) {
        if let requestNewPlaylist {
          requestNewPlaylist(NewPlaylistRequest(tracks: tracks, isPractice: false))
        }
      }
    )
    items.append(
      LuminousActionSheetItem(
        title: L10n.t(.newPracticePlaylistEllipsis, language: lang),
        useGuitarIcon: true
      ) {
        if let requestNewPlaylist {
          requestNewPlaylist(NewPlaylistRequest(tracks: tracks, isPractice: true))
        }
      }
    )
    modals.presentActionSheet(
      LuminousActionSheetConfig(
        title: L10n.t(.addAllToPlaylistTitle, language: lang),
        subtitle: L10n.f(.addToPlaylistSelectedCount, language: lang, tracks.count),
        items: items
      )
    )
  }
}

// MARK: - 文件夹 tab

struct FoldersPage: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var derived: LibraryDerived
  @EnvironmentObject var modals: LuminousModalPresenter
  @EnvironmentObject var swipeCoordinator: SwipeRowCoordinator
  @Environment(\.requestNewPlaylist) private var requestNewPlaylist
  @Environment(\.colorScheme) private var scheme

  @Binding var location: FolderLocation?
  @Binding var editing: Track?
  @Binding var batch: TrackBatch?
  let bottomClearance: CGFloat
  let onAddFolder: () -> Void

  private var mode: FolderDisplayMode { model.settings.folderDisplayMode }

  private var openedLocation: FolderLocation? {
    guard let loc = location, model.roots.contains(where: { $0.id == loc.rootID }) else {
      return nil
    }
    return loc
  }

  private var fabBottomPadding: CGFloat {
    playback.currentTrack == nil ? 80 : 146
  }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Group {
        if mode == .flat {
          flatList
        } else if let loc = openedLocation {
          FolderBrowserView(
            location: loc,
            navigate: { location = $0 },
            editing: $editing,
            onBatchEdit: batchEdit,
            onRemoveRoot: confirmRemoveRoot,
            bottomClearance: bottomClearance,
            modeToggle: modeToggle)
        } else {
          rootList
        }
      }

      if mode == .flat || openedLocation == nil {
        LuminousFloatingFAB(
          systemImage: "folder.badge.plus",
          accessibilityLabel: L10n.t(
            .libraryAddFolderAccessibility, language: model.resolvedLanguage),
          action: onAddFolder
        )
        .padding(.trailing, 18)
        .padding(.bottom, fabBottomPadding)
        .ignoresSafeArea(.keyboard, edges: .bottom)
      }
    }
  }

  private func confirmRemoveRoot(_ root: LibraryRoot) {
    let lang = model.resolvedLanguage
    let rootDisplayName = model.displayName(for: root)
    let count = derived.out.rootCounts[root.id] ?? 0
    let rule = model.effectiveFolderRule(rootID: root.id, path: "")
    modals.presentConfirm(
      LuminousConfirmConfig(
        title: L10n.f(.folderRemoveConfirmTitle, language: lang, rootDisplayName),
        message: L10n.t(.folderRemoveConfirmMessage, language: lang),
        preview: LuminousModalItemPreview(
          title: rootDisplayName,
          subtitle: L10n.f(.mediaCount, language: lang, count),
          systemImage: "folder.fill",
          isPractice: rule.isPracticeFolder,
          badgeText: rule.isPracticeFolder ? L10n.t(.badgePractice, language: lang) : nil),
        confirmTitle: L10n.t(.folderRemoveConfirmButton, language: lang),
        cancelTitle: L10n.t(.cancel, language: lang),
        isDestructive: true
      ) {
        if location?.rootID == root.id { location = nil }
        model.removeRoot(root)
        model.banner = L10n.f(.folderRemovedBanner, language: lang, rootDisplayName)
      }
    )
  }

  private func batchEdit(_ tracks: [Track]) {
    guard !tracks.isEmpty else { return }
    batch = TrackBatch(tracks: tracks)
  }

  private var modeToggle: some View {
    let lang = model.resolvedLanguage
    return LuminousGlassIconButton(
      systemImage: mode == .tree ? "list.bullet.indent" : "list.bullet",
      size: 34,
      iconSize: 14,
      tint: LuminousPalette.accentText(scheme),
      accessibilityLabel: L10n.t(
        mode == .tree
          ? .libraryToggleTreeToFlatAccessibility : .libraryToggleFlatToTreeAccessibility,
        language: lang)
    ) {
      swipeCoordinator.closeAll()
      model.updateSettings { $0.folderDisplayMode = mode == .tree ? .flat : .tree }
    }
  }

  // MARK: Tree root list

  private var rootList: some View {
    let lang = model.resolvedLanguage
    let counts = derived.out.rootCounts
    let roots = model.roots.sorted { a, b in
      if (a.id == LibraryRoot.documentsID) != (b.id == LibraryRoot.documentsID) {
        return a.id == LibraryRoot.documentsID
      }
      return LibraryIndex.naturalLess(model.displayName(for: a), model.displayName(for: b))
    }

    return ScrollView {
      LazyVStack(spacing: 10) {
        HStack {
          Text(L10n.f(.libraryRootFoldersHeader, language: lang, model.roots.count))
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
          Spacer()
          modeToggle
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)

        ForEach(roots) { root in
          rootCardRow(root, count: counts[root.id] ?? 0)
        }

        if model.tracks.isEmpty && !model.isScanning {
          EmptyStateView(
            symbol: "folder.badge.plus",
            title: L10n.t(.libraryEmptyFoldersTitle, language: lang),
            message: L10n.t(.libraryEmptyFoldersMessage, language: lang)
          )
          .padding(.top, 12)
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, bottomClearance)
    }
    .scrollIndicators(.hidden)
    .refreshable { await model.rescan() }
  }

  private func rootCardRow(_ root: LibraryRoot, count: Int) -> some View {
    let lang = model.resolvedLanguage
    let rootDisplayName = model.displayName(for: root)
    let rule = model.effectiveFolderRule(rootID: root.id, path: "")
    let direct = model.folderRule(rootID: root.id, path: "")
    var actions: [LuminousSwipeAction] = [
      LuminousSwipeAction(
        id: "practice-\(root.id)",
        title: L10n.t(
          direct.isPracticeFolder ? .swipeUnsetPractice : .swipePractice, language: lang),
        systemImage: "guitars",
        style: .amber
      ) {
        model.setFolderPractice(rootID: root.id, path: "", enabled: !direct.isPracticeFolder)
      }
    ]
    if root.id != LibraryRoot.documentsID {
      actions.append(
        LuminousSwipeAction(
          id: "remove-\(root.id)",
          title: L10n.t(.swipeRemove, language: lang),
          systemImage: "trash",
          style: .crimson
        ) {
          confirmRemoveRoot(root)
        }
      )
    } else {
      actions.append(
        LuminousSwipeAction(
          id: "rescan-\(root.id)",
          title: L10n.t(.swipeRescan, language: lang),
          systemImage: "arrow.clockwise",
          style: .indigo
        ) {
          Task { await model.rescanRoot(root) }
        }
      )
    }

    return LuminousSwipeRow(
      coordinator: swipeCoordinator,
      rowID: "root-\(root.id)",
      actions: actions
    ) {
      HStack(spacing: 12) {
        Button {
          swipeCoordinator.closeAll()
          location = FolderLocation(rootID: root.id, path: "")
        } label: {
          HStack(spacing: 12) {
            FolderIconTile(rule: rule, offline: root.isOffline, seed: root.id)
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 6) {
                Text(rootDisplayName)
                  .font(.subheadline.weight(.bold))
                  .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                  .lineLimit(1)
                FolderBadges(rule: rule, offline: root.isOffline, verbosePractice: true)
              }
              Text(L10n.f(.mediaCount, language: lang, count))
                .font(.caption.monospacedDigit())
                .foregroundStyle(LuminousPalette.inkMuted(scheme))
            }
            Spacer(minLength: 4)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        Button {
          swipeCoordinator.closeAll()
          FolderActionSheetBuilder.present(
            modals: modals,
            model: model,
            title: rootDisplayName,
            rootID: root.id,
            path: "",
            trackCount: count,
            root: root,
            onBatchEdit: batchEdit,
            onRequestAddToPlaylist: { list in
              FolderActionSheetBuilder.presentPlaylistPickerSheet(
                modals: modals, model: model, tracks: list,
                requestNewPlaylist: requestNewPlaylist)
            },
            onRemoveRoot: confirmRemoveRoot)
        } label: {
          Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t(.libraryFolderMenuAccessibility, language: lang))
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 11)
      .luminousCard(cornerRadius: 18)
    }
  }

  // MARK: Flat view

  private var flatList: some View {
    let lang = model.resolvedLanguage
    let groups = derived.out.folderGroups.sorted { a, b in
      if a.rootID != b.rootID {
        return LibraryIndex.naturalLess(model.rootName(a.rootID), model.rootName(b.rootID))
      }
      return LibraryIndex.naturalLess(a.path, b.path)
    }

    return ScrollView {
      LazyVStack(spacing: 12) {
        HStack {
          Text(L10n.f(.libraryFlatFoldersHeader, language: lang, groups.count))
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
          Spacer()
          modeToggle
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)

        if groups.isEmpty && derived.isReady {
          EmptyStateView(
            symbol: "folder",
            title: L10n.t(.libraryEmptyFlatTitle, language: lang),
            message: L10n.t(.libraryEmptyFlatMessage, language: lang)
          )
          .padding(.top, 12)
        }

        ForEach(groups) { g in
          VStack(alignment: .leading, spacing: 8) {
            flatHeader(g)
            ForEach(g.tracks) { t in
              LuminousTrackCardRow(
                track: t,
                list: g.tracks,
                subtitleOverride: t.location.fileName,
                editing: $editing)
            }
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, bottomClearance)
    }
    .scrollIndicators(.hidden)
    .refreshable { await model.rescan() }
  }

  private func flatHeader(_ g: FolderGroup) -> some View {
    let rule = model.effectiveFolderRule(rootID: g.rootID, path: g.path)
    let root = model.roots.first { $0.id == g.rootID }
    let isRoot = FolderRule.normalizeFolderPath(g.path).isEmpty
    let name = model.rootName(g.rootID)
    let title = isRoot ? name : name + " / " + g.path
    return HStack(spacing: 7) {
      if rule.isPracticeFolder {
        GuitarVectorIcon(size: 14, lineWidth: 2.0)
          .foregroundStyle(LuminousPalette.accentText(scheme))
      } else {
        Image(systemName: "folder.fill")
          .font(.caption)
          .foregroundStyle(LuminousPalette.indigo)
      }
      Text(title)
        .font(.footnote.weight(.bold))
        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
        .lineLimit(1)
      FolderBadges(rule: rule, offline: root?.isOffline ?? false)
      Spacer(minLength: 4)
      Button {
        FolderActionSheetBuilder.present(
          modals: modals,
          model: model,
          title: title,
          rootID: g.rootID,
          path: g.path,
          trackCount: g.tracks.count,
          root: isRoot ? root : nil,
          onBatchEdit: batchEdit,
          onRequestAddToPlaylist: { list in
            FolderActionSheetBuilder.presentPlaylistPickerSheet(
              modals: modals, model: model, tracks: list, requestNewPlaylist: requestNewPlaylist)
          },
          onRemoveRoot: confirmRemoveRoot)
      } label: {
        Image(systemName: "ellipsis")
          .font(.caption.weight(.semibold))
          .foregroundStyle(LuminousPalette.inkMuted(scheme))
          .frame(width: 30, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, 4)
    .padding(.top, 4)
  }
}

/// Tinted frosted folder icon medallion (custom GuitarVectorIcon for practice folders).
struct FolderIconTile: View {
  @Environment(\.colorScheme) private var scheme
  let rule: FolderRule
  var offline = false
  var seed: String = ""
  var size: CGFloat = 42

  var body: some View {
    let isEmerald = !rule.isPracticeFolder && !offline && rule.isExcludedFromAutoGrouping
    let bg: Color = {
      if offline { return LuminousPalette.pillMuted(scheme) }
      if rule.isPracticeFolder {
        return LuminousPalette.coral.opacity(scheme == .dark ? 0.22 : 0.14)
      }
      if isEmerald {
        return LuminousPalette.emerald.opacity(scheme == .dark ? 0.20 : 0.14)
      }
      return LuminousPalette.indigo.opacity(scheme == .dark ? 0.22 : 0.14)
    }()
    let fg: Color = {
      if offline { return LuminousPalette.inkMuted(scheme) }
      if rule.isPracticeFolder { return LuminousPalette.accentText(scheme) }
      if isEmerald { return LuminousPalette.emerald }
      return scheme == .dark ? Color(red: 0.65, green: 0.71, blue: 0.99) : LuminousPalette.indigo
    }()

    ZStack {
      RoundedRectangle(cornerRadius: 13, style: .continuous).fill(bg)
      if offline {
        Image(systemName: "externaldrive.badge.xmark")
          .font(.system(size: size * 0.44, weight: .semibold))
          .foregroundStyle(fg)
      } else if rule.isPracticeFolder {
        GuitarVectorIcon(size: size * 0.50, lineWidth: 1.9)
          .foregroundStyle(fg)
      } else {
        Image(systemName: "folder")
          .font(.system(size: size * 0.44, weight: .semibold))
          .foregroundStyle(fg)
      }
    }
    .frame(width: size, height: size)
  }
}

/// Reusable Luminous Glass track card wrapped in `LuminousSwipeRow` (Amber 练习 + Indigo 编辑).
struct LuminousTrackCardRow: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var swipeCoordinator: SwipeRowCoordinator
  let track: Track
  let list: [Track]
  var showArtwork = true
  var trackNumberPrefix: String? = nil
  var subtitleOverride: String? = nil
  @Binding var editing: Track?

  var body: some View {
    let lang = model.resolvedLanguage
    LuminousSwipeRow(
      coordinator: swipeCoordinator,
      rowID: "track-\(track.id)",
      actions: [
        LuminousSwipeAction(
          id: "prac-\(track.id)",
          title: L10n.t(.swipePractice, language: lang),
          systemImage: "guitars",
          style: .amber
        ) {
          model.play(list, from: track, practice: true)
        },
        LuminousSwipeAction(
          id: "edit-\(track.id)",
          title: L10n.t(.swipeTags, language: lang),
          systemImage: "square.and.pencil",
          style: .indigo
        ) {
          editing = track
        },
      ]
    ) {
      Button {
        swipeCoordinator.closeAll()
        model.play(list, from: track)
      } label: {
        HStack(spacing: 8) {
          if let num = trackNumberPrefix {
            Text(num)
              .font(.footnote.weight(.semibold).monospacedDigit())
              .foregroundStyle(.secondary)
              .frame(width: 22)
          }
          TrackRow(track: track, showArtwork: showArtwork, subtitleOverride: subtitleOverride)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .luminousCard(cornerRadius: 16)
      }
      .buttonStyle(.plain)
      .contextMenu { TrackContextMenu(track: track, editing: $editing) }
    }
  }
}

// MARK: - Hierarchical Folder Browser

struct FolderBrowserView<ModeToggle: View>: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var modals: LuminousModalPresenter
  @EnvironmentObject var swipeCoordinator: SwipeRowCoordinator
  @Environment(\.requestNewPlaylist) private var requestNewPlaylist
  @Environment(\.colorScheme) private var scheme

  let location: FolderLocation
  let navigate: (FolderLocation?) -> Void
  @Binding var editing: Track?
  let onBatchEdit: ([Track]) -> Void
  let onRemoveRoot: (LibraryRoot) -> Void
  let bottomClearance: CGFloat
  let modeToggle: ModeToggle

  @State private var listing: FolderListing?
  @State private var tracksVersion = 0

  private struct LoadKey: Hashable {
    var location: FolderLocation
    var version: Int
  }

  private var crumbs: [(path: String, name: String)] {
    var out: [(String, String)] = []
    var acc = ""
    for comp in location.path.split(separator: "/") {
      acc = acc.isEmpty ? String(comp) : acc + "/" + comp
      out.append((acc, String(comp)))
    }
    return out
  }

  var body: some View {
    let lang = model.resolvedLanguage
    let normPath = FolderRule.normalizeFolderPath(location.path)
    let current = listing.flatMap { $0.rootID == location.rootID && $0.path == normPath ? $0 : nil }
    let rule = model.effectiveFolderRule(rootID: location.rootID, path: normPath)
    let subs = current?.subfolders ?? []
    let items = current?.tracks ?? []
    let root = model.roots.first { $0.id == location.rootID }

    ScrollView {
      LazyVStack(spacing: 10) {
        header(path: normPath, all: current?.allTracks ?? [], root: root)

        if rule.isPracticeFolder {
          RuleBanner(
            useGuitar: true,
            symbol: "guitars",
            tint: LuminousPalette.coral,
            text: L10n.t(.folderBannerPractice, language: lang))
        }
        if rule.isExcludedFromAutoGrouping {
          RuleBanner(
            useGuitar: false,
            symbol: "rectangle.stack.badge.minus",
            tint: .secondary,
            text: L10n.t(.folderBannerExcluded, language: lang))
        }

        if current == nil {
          ProgressView()
            .tint(LuminousPalette.coral)
            .padding(24)
        } else {
          if !subs.isEmpty {
            ForEach(subs) { sub in subfolderCard(sub) }
          }
          if !items.isEmpty {
            ForEach(items) { t in
              LuminousTrackCardRow(
                track: t,
                list: items,
                subtitleOverride: t.location.fileName,
                editing: $editing)
            }
          }
          if subs.isEmpty && items.isEmpty {
            EmptyStateView(
              symbol: "folder", title: L10n.t(.libraryEmptyFolderSingle, language: lang),
              message: ""
            )
            .padding(.top, 12)
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, bottomClearance)
    }
    .scrollIndicators(.hidden)
    .refreshable {
      if let root { await model.rescanRoot(root) }
    }
    .onReceive(model.$tracks.dropFirst()) { _ in tracksVersion &+= 1 }
    .task(id: LoadKey(location: location, version: tracksVersion)) {
      let tracks = model.tracks
      let loc = location
      let result = await Task.detached(priority: .userInitiated) {
        LibraryIndex.browseFolder(tracks, rootID: loc.rootID, path: loc.path)
      }.value
      if !Task.isCancelled { listing = result }
    }
  }

  private func header(path: String, all: [Track], root: LibraryRoot?) -> some View {
    let lang = model.resolvedLanguage
    let crumbs = self.crumbs
    let currentTitle = crumbs.last?.name ?? model.rootName(location.rootID)
    return HStack(spacing: 6) {
      LuminousGlassIconButton(
        systemImage: "chevron.left",
        size: 34,
        iconSize: 14,
        tint: LuminousPalette.accentText(scheme),
        accessibilityLabel: L10n.t(.libraryBackParentAccessibility, language: lang)
      ) {
        goUp(path)
      }

      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 4) {
            crumb(L10n.t(.libraryRootBreadcrumb, language: lang), current: false) { navigate(nil) }
            Text("›").foregroundStyle(LuminousPalette.inkMuted(scheme))
            crumb(model.rootName(location.rootID), current: path.isEmpty, bold: true) {
              navigate(FolderLocation(rootID: location.rootID, path: ""))
            }
            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
              Text("›").foregroundStyle(LuminousPalette.inkMuted(scheme))
              crumb(c.name, current: i == crumbs.count - 1) {
                navigate(FolderLocation(rootID: location.rootID, path: c.path))
              }
            }
            Color.clear.frame(width: 1, height: 1).id("crumbEnd")
          }
          .padding(.horizontal, 4)
        }
        .onAppear { proxy.scrollTo("crumbEnd", anchor: .trailing) }
        .onChange(of: path) { _, _ in proxy.scrollTo("crumbEnd", anchor: .trailing) }
      }

      LuminousGlassIconButton(
        systemImage: "ellipsis",
        size: 34,
        iconSize: 14,
        accessibilityLabel: L10n.t(.libraryCurrentFolderMenuAccessibility, language: lang)
      ) {
        FolderActionSheetBuilder.present(
          modals: modals,
          model: model,
          title: currentTitle,
          rootID: location.rootID,
          path: path,
          trackCount: all.count,
          root: path.isEmpty ? root : nil,
          onBatchEdit: onBatchEdit,
          onRequestAddToPlaylist: { list in
            FolderActionSheetBuilder.presentPlaylistPickerSheet(
              modals: modals, model: model, tracks: list, requestNewPlaylist: requestNewPlaylist)
          },
          onRemoveRoot: onRemoveRoot)
      }

      modeToggle
    }
    .padding(.vertical, 4)
  }

  private func crumb(
    _ title: String, current: Bool, bold: Bool = false, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(title)
        .font(.footnote.weight(bold || current ? .bold : .medium))
        .foregroundStyle(
          current ? LuminousPalette.inkPrimary(scheme) : LuminousPalette.accentText(scheme)
        )
        .lineLimit(1)
        .padding(.vertical, 6)
    }
    .buttonStyle(.plain)
  }

  private func goUp(_ path: String) {
    swipeCoordinator.closeAll()
    if path.isEmpty {
      navigate(nil)
    } else {
      let parent = (path as NSString).deletingLastPathComponent
      navigate(FolderLocation(rootID: location.rootID, path: parent))
    }
  }

  private func subfolderCard(_ sub: FolderNode) -> some View {
    let lang = model.resolvedLanguage
    let rule = model.effectiveFolderRule(rootID: sub.rootID, path: sub.path)
    let direct = model.folderRule(rootID: sub.rootID, path: sub.path)
    return LuminousSwipeRow(
      coordinator: swipeCoordinator,
      rowID: "sub-\(sub.rootID)-\(sub.path)",
      actions: [
        LuminousSwipeAction(
          id: "sub-prac-\(sub.path)",
          title: L10n.t(
            direct.isPracticeFolder ? .swipeUnsetPractice : .swipePractice, language: lang),
          systemImage: "guitars",
          style: .amber
        ) {
          model.setFolderPractice(
            rootID: sub.rootID, path: sub.path, enabled: !direct.isPracticeFolder)
        }
      ]
    ) {
      HStack(spacing: 12) {
        Button {
          swipeCoordinator.closeAll()
          navigate(FolderLocation(rootID: sub.rootID, path: sub.path))
        } label: {
          HStack(spacing: 12) {
            FolderIconTile(rule: rule, size: 38)
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text(sub.name)
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                  .lineLimit(1)
                FolderBadges(rule: rule)
              }
              Text(
                sub.subfolderCount > 0
                  ? L10n.f(
                    .subfolderStatsWithSubs, language: lang, sub.trackCount, sub.subfolderCount)
                  : L10n.f(.subfolderStatsOnlyMedia, language: lang, sub.trackCount)
              )
              .font(.caption.monospacedDigit())
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        Button {
          FolderActionSheetBuilder.present(
            modals: modals,
            model: model,
            title: sub.name,
            rootID: sub.rootID,
            path: sub.path,
            trackCount: sub.trackCount,
            root: nil,
            onBatchEdit: onBatchEdit,
            onRequestAddToPlaylist: { list in
              FolderActionSheetBuilder.presentPlaylistPickerSheet(
                modals: modals, model: model, tracks: list,
                requestNewPlaylist: requestNewPlaylist)
            },
            onRemoveRoot: nil)
        } label: {
          Image(systemName: "ellipsis")
            .font(.caption.weight(.semibold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t(.librarySubfolderMenuAccessibility, language: lang))
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .luminousCard(cornerRadius: 16)
    }
  }
}

struct RuleBanner: View {
  @Environment(\.colorScheme) private var scheme
  var useGuitar = false
  let symbol: String
  let tint: Color
  let text: String

  var body: some View {
    HStack(alignment: .center, spacing: 9) {
      if useGuitar {
        GuitarVectorIcon(size: 16, lineWidth: 2.0)
          .foregroundStyle(LuminousPalette.accentText(scheme))
      } else {
        Image(systemName: symbol)
          .font(.footnote.weight(.semibold))
          .foregroundStyle(tint == .secondary ? LuminousPalette.inkMuted(scheme) : tint)
      }
      Text(text)
        .font(.caption.weight(.medium))
        .foregroundStyle(LuminousPalette.inkSecondary(scheme))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 13)
    .padding(.vertical, 10)
    .background {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .fill(
          tint == .secondary
            ? LuminousPalette.pillMuted(scheme)
            : tint.opacity(scheme == .dark ? 0.16 : 0.10))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(
          tint == .secondary ? LuminousPalette.glassBorder(scheme) : tint.opacity(0.28),
          lineWidth: 1)
    }
  }
}

// MARK: - 视频 / TrackListView

struct TrackListView: View {
  @EnvironmentObject var model: AppModel
  let tracks: [Track]
  @Binding var editing: Track?
  var emptyTitle: String? = nil
  var emptySymbol = "music.note"
  var bottomClearance: CGFloat = 140

  var body: some View {
    let lang = model.resolvedLanguage
    ScrollView {
      if tracks.isEmpty {
        EmptyStateView(
          symbol: emptySymbol,
          title: emptyTitle ?? L10n.t(.libraryEmptyFilesTitle, language: lang),
          message: L10n.t(.libraryEmptyTracksMessage, language: lang)
        )
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, bottomClearance)
      } else {
        LazyVStack(spacing: 9) {
          ForEach(tracks) { t in
            LuminousTrackCardRow(track: t, list: tracks, editing: $editing)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, bottomClearance)
      }
    }
    .scrollIndicators(.hidden)
    .refreshable { await model.rescan() }
  }
}

// MARK: - Albums

struct AlbumGridView: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.colorScheme) private var scheme
  let albums: [AlbumGroup]
  var isReady = true
  var bottomClearance: CGFloat = 140
  private let columns = [GridItem(.adaptive(minimum: 152), spacing: 14)]

  var body: some View {
    let lang = model.resolvedLanguage
    ScrollView {
      if albums.isEmpty {
        if isReady {
          EmptyStateView(
            symbol: "square.stack",
            title: L10n.t(.libraryEmptyAlbumsTitle, language: lang),
            message: L10n.t(.libraryEmptyAlbumsMessage, language: lang)
          )
          .padding(.horizontal, 16)
          .padding(.top, 16)
        } else {
          ProgressView().tint(LuminousPalette.coral).padding(40)
        }
      } else {
        LazyVGrid(columns: columns, spacing: 14) {
          ForEach(albums) { album in
            NavigationLink {
              AlbumDetailView(initial: album)
            } label: {
              VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                  ArtworkView(
                    url: album.coverTrack.flatMap { model.artworkURL(for: $0) },
                    size: geo.size.width,
                    symbol: "square.stack",
                    seed: album.title,
                    cornerRadius: 14)
                }
                .aspectRatio(1, contentMode: .fit)
                VStack(alignment: .leading, spacing: 2) {
                  Text(album.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                    .lineLimit(1)
                  Text(album.albumArtist)
                    .font(.caption)
                    .foregroundStyle(LuminousPalette.inkMuted(scheme))
                    .lineLimit(1)
                }
                .padding(.horizontal, 2)
              }
              .padding(10)
              .luminousCard(cornerRadius: 18)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, bottomClearance)
      }
    }
    .scrollIndicators(.hidden)
    .refreshable { await model.rescan() }
  }
}

struct AlbumDetailView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var derived: LibraryDerived
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var modals: LuminousModalPresenter
  @Environment(\.requestNewPlaylist) private var requestNewPlaylist
  @Environment(\.colorScheme) private var scheme
  let initial: AlbumGroup
  @State private var editing: Track?
  @State private var batch: TrackBatch?

  private var album: AlbumGroup {
    if let live = derived.out.albumsByID[initial.id] { return live }
    var a = initial
    a.tracks = initial.tracks.compactMap { model.track(id: $0.id) }
    return a
  }

  var body: some View {
    let album = self.album
    ZStack {
      LuminousBackdrop(style: .library)
      ScrollView {
        LazyVStack(spacing: 12) {
          // Hero album card
          VStack(spacing: 12) {
            ArtworkView(
              url: album.coverTrack.flatMap { model.artworkURL(for: $0) },
              size: 204,
              symbol: "square.stack",
              seed: album.title,
              cornerRadius: 22
            )
            .shadow(color: LuminousPalette.coral.opacity(0.24), radius: 18, y: 8)

            Text(album.title)
              .font(.title3.weight(.bold))
              .foregroundStyle(LuminousPalette.inkPrimary(scheme))
              .multilineTextAlignment(.center)
            Text(subtitle(album))
              .font(.caption.monospacedDigit())
              .foregroundStyle(LuminousPalette.inkMuted(scheme))

            HStack(spacing: 10) {
              let lang = model.resolvedLanguage
              Button {
                if let first = album.tracks.first { model.play(album.tracks, from: first) }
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

              Button {
                if let first = album.tracks.first {
                  model.play(album.tracks, from: first, practice: true)
                }
              } label: {
                HStack(spacing: 6) {
                  GuitarVectorIcon(size: 16)
                  Text(L10n.t(.albumPracticePlay, language: lang))
                }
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
            .disabled(album.tracks.isEmpty)
          }
          .padding(18)
          .luminousCard(cornerRadius: 24)

          if model.batchProgress != nil {
            BatchProgressStrip()
          }

          if album.isUnknown && model.batchProgress == nil {
            let lang = model.resolvedLanguage
            Button {
              BatchJobs.autoMatch(model, album.tracks)
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "wand.and.stars")
                  .font(.title3)
                  .foregroundStyle(LuminousPalette.accentText(scheme))
                VStack(alignment: .leading, spacing: 2) {
                  Text(L10n.t(.albumAutoIdentifyTitle, language: lang))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                  Text(L10n.t(.albumAutoIdentifySubtitle, language: lang))
                    .font(.caption)
                    .foregroundStyle(LuminousPalette.inkMuted(scheme))
                }
                Spacer(minLength: 0)
              }
              .padding(14)
              .luminousCard(cornerRadius: 18)
            }
            .buttonStyle(.plain)
          }

          ForEach(album.tracks) { t in
            LuminousTrackCardRow(
              track: t,
              list: album.tracks,
              showArtwork: false,
              trackNumberPrefix: t.displayTrackNumber.map(String.init) ?? "–",
              subtitleOverride: t.displayArtist,
              editing: $editing)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, playback.currentTrack == nil ? 96 : 162)
      }
      .scrollIndicators(.hidden)
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          presentAlbumMenu(album)
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(L10n.t(.albumMenuAccessibility, language: model.resolvedLanguage))
      }
    }
    .sheet(item: $editing) { t in
      MetadataEditorView(track: t)
        .environment(\.appLanguage, model.resolvedLanguage)
        .environmentObject(model)
    }
    .sheet(item: $batch) { b in
      MetadataEditorView(tracks: b.tracks)
        .environment(\.appLanguage, model.resolvedLanguage)
        .environmentObject(model)
    }
  }

  private func presentAlbumMenu(_ album: AlbumGroup) {
    let lang = model.resolvedLanguage
    var items: [LuminousActionSheetItem] = [
      LuminousActionSheetItem(
        title: L10n.t(.folderActionAddAllToPlaylist, language: lang),
        systemImage: "text.badge.plus",
        isDisabled: album.tracks.isEmpty
      ) {
        FolderActionSheetBuilder.presentPlaylistPickerSheet(
          modals: modals, model: model, tracks: album.tracks,
          requestNewPlaylist: requestNewPlaylist)
      }
    ]
    if model.batchProgress != nil {
      items.append(
        LuminousActionSheetItem(
          title: L10n.t(.albumCancelBatch, language: lang), systemImage: "xmark.circle"
        ) {
          BatchJobs.cancel()
        }
      )
    } else {
      items.append(
        LuminousActionSheetItem(
          title: L10n.t(.albumBatchAutoMatch, language: lang),
          systemImage: "wand.and.stars",
          isDisabled: album.tracks.isEmpty
        ) {
          BatchJobs.autoMatch(model, album.tracks)
        }
      )
    }
    items.append(
      LuminousActionSheetItem(
        title: L10n.t(.albumBatchEdit, language: lang),
        systemImage: "square.and.pencil",
        isDisabled: album.tracks.isEmpty
      ) {
        batch = TrackBatch(tracks: album.tracks)
      }
    )
    modals.presentActionSheet(
      LuminousActionSheetConfig(
        title: album.title,
        subtitle: subtitle(album),
        items: items))
  }

  private func subtitle(_ album: AlbumGroup) -> String {
    let lang = model.resolvedLanguage
    var parts = [album.albumArtist]
    if let y = album.year { parts.append(String(y)) }
    parts.append(
      L10n.f(
        .albumTracksSummary, language: lang, album.tracks.count,
        PracticeMath.formatDuration(album.totalDurationMs)))
    return parts.joined(separator: " · ")
  }
}

// MARK: - Artists

struct ArtistListView: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.colorScheme) private var scheme
  let artists: [ArtistGroup]
  var isReady = true
  var bottomClearance: CGFloat = 140

  var body: some View {
    let lang = model.resolvedLanguage
    ScrollView {
      if artists.isEmpty {
        if isReady {
          EmptyStateView(
            symbol: "person.2",
            title: L10n.t(.libraryEmptyArtistsTitle, language: lang),
            message: L10n.t(.libraryEmptyArtistsMessage, language: lang)
          )
          .padding(.horizontal, 16)
          .padding(.top, 16)
        } else {
          ProgressView().tint(LuminousPalette.coral).padding(40)
        }
      } else {
        LazyVStack(spacing: 10) {
          ForEach(artists) { a in
            NavigationLink {
              ArtistDetailView(initial: a)
            } label: {
              HStack(spacing: 12) {
                ArtworkView(
                  url: a.tracks.first(where: { $0.artworkFile != nil }).flatMap {
                    model.artworkURL(for: $0)
                  },
                  size: 46,
                  symbol: "person.fill",
                  seed: a.name,
                  cornerRadius: 23
                )
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                  Text(a.name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                    .lineLimit(1)
                  Text(
                    L10n.f(
                      .artistAlbumsTracksSummary, language: lang, a.albums.count, a.tracks.count)
                  )
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
                }
                Spacer()
                Image(systemName: "chevron.right")
                  .font(.caption2.weight(.semibold))
                  .foregroundStyle(LuminousPalette.inkMuted(scheme))
              }
              .padding(.horizontal, 12)
              .padding(.vertical, 10)
              .luminousCard(cornerRadius: 18)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, bottomClearance)
      }
    }
    .scrollIndicators(.hidden)
    .refreshable { await model.rescan() }
  }
}

struct ArtistDetailView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var derived: LibraryDerived
  @EnvironmentObject var playback: PlaybackController
  @EnvironmentObject var modals: LuminousModalPresenter
  @Environment(\.requestNewPlaylist) private var requestNewPlaylist
  @Environment(\.colorScheme) private var scheme
  let initial: ArtistGroup
  @State private var editing: Track?

  private var artist: ArtistGroup {
    if let live = derived.out.artistsByID[initial.id] { return live }
    var a = initial
    a.tracks = initial.tracks.compactMap { model.track(id: $0.id) }
    return a
  }

  var body: some View {
    let lang = model.resolvedLanguage
    let artist = self.artist
    ZStack {
      LuminousBackdrop(style: .library)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if artist.albums.count > 1 || artist.albums.first?.isUnknown == false {
            Text(L10n.t(.artistAlbumsHeader, language: lang))
              .font(.caption.weight(.bold))
              .foregroundStyle(LuminousPalette.inkMuted(scheme))
              .padding(.horizontal, 4)
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 12) {
                ForEach(artist.albums) { album in
                  NavigationLink {
                    AlbumDetailView(initial: album)
                  } label: {
                    VStack(alignment: .leading, spacing: 6) {
                      ArtworkView(
                        url: album.coverTrack.flatMap { model.artworkURL(for: $0) },
                        size: 122,
                        symbol: "square.stack",
                        seed: album.title,
                        cornerRadius: 14)
                      Text(album.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LuminousPalette.inkPrimary(scheme))
                        .lineLimit(1)
                        .frame(width: 122, alignment: .leading)
                    }
                    .padding(8)
                    .luminousCard(cornerRadius: 18)
                  }
                  .buttonStyle(.plain)
                }
              }
            }
          }

          Text(L10n.f(.artistSongsHeader, language: lang, artist.tracks.count))
            .font(.caption.weight(.bold))
            .foregroundStyle(LuminousPalette.inkMuted(scheme))
            .padding(.horizontal, 4)
            .padding(.top, 4)

          ForEach(artist.tracks) { t in
            LuminousTrackCardRow(
              track: t,
              list: artist.tracks,
              subtitleOverride: t.displayAlbum,
              editing: $editing)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, playback.currentTrack == nil ? 96 : 162)
      }
      .scrollIndicators(.hidden)
    }
    .navigationTitle(artist.name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          FolderActionSheetBuilder.presentPlaylistPickerSheet(
            modals: modals, model: model, tracks: artist.tracks,
            requestNewPlaylist: requestNewPlaylist)
        } label: {
          Image(systemName: "text.badge.plus")
        }
        .accessibilityLabel(L10n.t(.folderActionAddAllToPlaylist, language: lang))
      }
    }
    .sheet(item: $editing) { t in
      MetadataEditorView(track: t)
        .environment(\.appLanguage, lang)
        .environmentObject(model)
    }
  }
}

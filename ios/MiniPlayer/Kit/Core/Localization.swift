// MiniPlayer ("Play") iOS — single-language localization (`zh`, `en`, `ja`) with
// System Default resolution and instant live switching.

import Foundation

/// User-selectable language preference persisted in `AppSettings`.
public enum AppLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
  case system
  case zh
  case en
  case ja

  public var id: String { rawValue }

  /// Resolves `.system` against `preferredLanguages` (`zh*` -> `.zh`, `ja*` -> `.ja`, else `.en`).
  public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> ResolvedLanguage
  {
    switch self {
    case .zh: return .zh
    case .en: return .en
    case .ja: return .ja
    case .system:
      let first = (preferredLanguages.first ?? "").lowercased()
      if first.hasPrefix("zh") { return .zh }
      if first.hasPrefix("ja") { return .ja }
      return .en
    }
  }

  /// Display label shown in Settings (native endonyms for explicit languages; localized for
  /// System).
  public func pickerLabel(in language: ResolvedLanguage) -> String {
    switch self {
    case .system: return L10n.t(.languageSystem, language: language)
    case .zh: return "中文"
    case .en: return "English"
    case .ja: return "日本語"
    }
  }
}

/// Concrete active UI language (`zh`, `en`, or `ja`).
public enum ResolvedLanguage: String, CaseIterable, Sendable, Hashable {
  case zh
  case en
  case ja

  public var htmlLang: String {
    switch self {
    case .zh: return "zh-Hans"
    case .en: return "en"
    case .ja: return "ja"
    }
  }

  public var localeIdentifier: String { htmlLang }
}

/// Complete catalog of UI strings across MiniPlayer Core, SwiftUI views, and LAN Web Studio.
public enum L10nKey: String, CaseIterable, Sendable {
  // MARK: Common actions & labels
  case cancel
  case save
  case done
  case ok
  case close
  case create
  case add
  case remove
  case delete
  case rename
  case reset
  case retry
  case apply
  case play
  case pause
  case unknown
  case more

  // MARK: Language settings
  case settingsLanguageSection
  case settingsLanguageTitle
  case settingsLanguageFooter
  case languageSystem

  // MARK: Root tabs & notices
  case tabLibrary
  case tabPlaylists
  case tabTone
  case playbackNoticeTitle

  // MARK: Library tabs & headers
  case libraryTabFolders
  case libraryTabAlbums
  case libraryTabArtists
  case libraryTabVideos
  case librarySettingsAccessibility
  case libraryScanning
  case libraryBatchProgress
  case libraryRootFoldersHeader
  case libraryFlatFoldersHeader
  case libraryRootBreadcrumb
  case libraryEmptyFoldersTitle
  case libraryEmptyFoldersMessage
  case libraryEmptyFlatTitle
  case libraryEmptyFlatMessage
  case libraryEmptyFolderSingle
  case libraryEmptyVideosTitle
  case libraryEmptyFilesTitle
  case libraryEmptyTracksMessage
  case libraryEmptyAlbumsTitle
  case libraryEmptyAlbumsMessage
  case libraryEmptyArtistsTitle
  case libraryEmptyArtistsMessage
  case libraryAddFolderAccessibility
  case libraryFolderMenuAccessibility
  case libraryCurrentFolderMenuAccessibility
  case librarySubfolderMenuAccessibility
  case libraryBackParentAccessibility
  case libraryToggleTreeToFlatAccessibility
  case libraryToggleFlatToTreeAccessibility
  case libraryDocumentsRootName

  // MARK: Sort orders & unknown metadata fallbacks
  case sortTitle
  case sortArtist
  case sortAlbum
  case sortRecentlyAdded
  case sortDuration
  case sortBpm
  case unknownAlbum
  case unknownArtist
  case untitledPlaylist

  // MARK: Badges & folder rules
  case badgePractice
  case badgePracticeFolder
  case badgeExcludedFromGrouping
  case badgeOffline
  case folderBannerPractice
  case folderBannerExcluded
  case folderActionSetPractice
  case folderActionUnsetPractice
  case folderActionPracticeInheritedSubtitle
  case folderActionPracticeSubtitle
  case folderActionSetExclude
  case folderActionUnsetExclude
  case folderActionExcludeSubtitle
  case folderActionAddAllToPlaylist
  case folderActionAddAllSubtitle
  case folderActionEmptySubtitle
  case folderActionCancelBatch
  case folderActionBatchAutoMatch
  case folderActionBatchAutoMatchSubtitle
  case folderActionBatchEdit
  case folderActionRescanRoot
  case folderActionRemoveRoot
  case folderActionRemoveRootSubtitle
  case folderRemoveConfirmTitle
  case folderRemoveConfirmMessage
  case folderRemoveConfirmButton
  case folderRemovedBanner
  case swipePractice
  case swipeUnsetPractice
  case swipeRemove
  case swipeRescan
  case swipeTags
  case swipeRename
  case swipeDelete

  // MARK: Counts & metadata displays
  case mediaCount
  case subfolderStatsWithSubs
  case subfolderStatsOnlyMedia
  case tracksCountShort
  case filesCountShort
  case albumTracksSummary
  case artistAlbumsTracksSummary
  case artistAlbumsHeader
  case artistSongsHeader
  case albumMenuAccessibility
  case albumPlayAll
  case albumPracticePlay
  case albumAutoIdentifyTitle
  case albumAutoIdentifySubtitle
  case albumCancelBatch
  case albumBatchAutoMatch
  case albumBatchEdit
  case addAllToPlaylistTitle
  case addToPlaylistSelectedCount
  case addToPlaylistMenuLabel
  case newPlaylistAction
  case newPlaylistEllipsis
  case newPracticePlaylistAction
  case newPracticePlaylistEllipsis
  case practicePlaylistPrefix
  case trackMenuEditTags
  case trackMenuDetectBpm

  // MARK: Playlists
  case playlistTabAll
  case playlistTabPractice
  case playlistTabBookmarks
  case playlistExportM3u8
  case playlistFabAccessibility
  case playlistMenuAccessibility
  case playlistItemMenuAccessibility
  case playlistNewTitle
  case playlistNewSubtitle
  case playlistNewWithFilesSubtitle
  case playlistNewWithFilesPracticeSubtitle
  case playlistNewPlaceholder
  case playlistTogglePracticeTitle
  case playlistTogglePracticeSubtitle
  case playlistCreatedBanner
  case playlistRenameTitle
  case playlistRenameSubtitle
  case playlistRenamePlaceholder
  case playlistRenamedBanner
  case playlistDeleteTitle
  case playlistDeleteMessage
  case playlistDeleteSubtitle
  case playlistDeleteButton
  case playlistDeletedBanner
  case playlistSwitchToNormal
  case playlistSetAsPractice
  case playlistSwitchPracticeSubtitle
  case playlistEmptyPracticeTitle
  case playlistEmptyAllTitle
  case playlistEmptyMessage
  case playlistItemsCount
  case playlistItemsWithBookmarks
  case playlistItemsNormalSuffix
  case playlistItemsPracticeSuffix
  case playlistChipSemitones
  case playlistChipAbPreset
  case playlistBookmarksEmptyTitle
  case playlistBookmarksEmptyMessage
  case playlistTrackCuesCount
  case playlistDeletedEmptyTitle
  case playlistDetailPracticeModeTitle
  case playlistDetailPracticeModeSubtitle
  case playlistDetailAddTracks
  case playlistDetailEmptyTitle
  case playlistDetailEmptyMessage
  case playlistDetailRemovedTrackBanner
  case playlistDetailMissingFile
  case playlistDetailAddTracksMenu
  case playlistDetailMoveUp
  case playlistDetailMoveDown
  case playlistDetailResetPreset
  case playlistDetailRemoveFromList
  case trackPickerPlaceholder
  case trackPickerTitle
  case trackPickerAddCount

  // MARK: AppModel banners & diagnostics
  case bannerOfflineRoots
  case bannerAddedFolder
  case bannerAddFolderFailed
  case bannerRescannedRoot
  case bannerFolderPracticeOn
  case bannerFolderPracticeOff
  case bannerFolderExcludeOn
  case bannerFolderExcludeOff
  case bannerBpmNotDetected
  case bannerCandidateApplied
  case bannerBatchUpdatedTags
  case bannerBatchMatchDone
  case bannerCachesCleared
  case bannerAddedToPlaylist
  case bannerAddedTracksToPlaylist
  case bannerBookmarkSaved
  case bannerBookmarkUpdated
  case diagnosticsHeader
  case diagnosticsAppLine
  case diagnosticsDeviceLine
  case diagnosticsLibraryLine
  case diagnosticsNowPlayingLine
  case diagnosticsPracticeLine
  case diagnosticsStemsLine
  case diagnosticsOn
  case diagnosticsOff
  case diagnosticsReady
  case diagnosticsNone

  // MARK: Repeat modes & playback
  case repeatAll
  case repeatOne
  case repeatOff
  case playbackPracticeLooping
  case playbackStemMixActive
  case playbackStemDownloadFailed
  case playbackStemCacheCorrupt
  case practiceVideoAudioUnavailable
  case playbackTrackUnavailable
  case playbackCustomVideoDecodeFailed
  case playbackVideoPlayFailed
  case playbackUnsupportedVideoFormat
  case miniPlayerNextAccessibility

  // MARK: Now Playing & Lyrics & Queue & Sleep Timer
  case nowPlayingTitle
  case nowPlayingPracticeExitPill
  case nowPlayingEmptyTitle
  case nowPlayingEmptyMessage
  case nowPlayingCollapseAccessibility
  case nowPlayingFullscreenAccessibility
  case nowPlayingSleepTimer
  case nowPlayingQueueTitle
  case nowPlayingVideoSeekMode
  case nowPlayingVideoSeekAuto
  case nowPlayingVideoSeekPrecise
  case nowPlayingFileDetails
  case nowPlayingShowLyricsAccessibility
  case nowPlayingHideLyricsAccessibility
  case nowPlayingLyricsPill
  case nowPlayingShuffleOnAccessibility
  case nowPlayingShuffleOffAccessibility
  case nowPlayingPreviousAccessibility
  case nowPlayingEnterPracticeAccessibility
  case nowPlayingCountInActive
  case nowPlayingCountInBadge
  case nowPlayingRestartFromAAccessibility
  case nowPlayingRewind5sAccessibility
  case nowPlayingForward5sAccessibility
  case nowPlayingProgressAccessibility
  case videoZoomReset
  case videoMirrorBadge
  case videoSurfaceAccessibility
  case videoExitFullscreenAccessibility
  case lyricsEmpty
  case lyricsFetchButton
  case lyricsNotFound
  case lyricsFetchFailed
  case sleepRemainingNotice
  case sleepAfterTrackNotice
  case sleepMinutesOption
  case sleepAfterCurrentTrack
  case sleepTurnOff

  // MARK: Practice Deck
  case practiceBarsInteger
  case practiceBarsSingular
  case practiceBarsDecimal
  case practiceLoopNone
  case practiceLoopWaitingB
  case practiceLoopPassCount
  case practiceLoopSuspended
  case practiceLoopModeOff
  case practiceLoopModeTrack
  case practiceLoopModeSection
  case practiceLoopModeOffFull
  case practiceLoopModeTrackFull
  case practiceLoopModeSectionFull
  case practiceLoopSectionShort
  case practiceLoopTrackShort
  case practiceSplitSectionShort
  case practiceSplitSectionHere
  case practiceSplitDisabledHint
  case practiceSplitAddedBanner
  case practiceSectionRenameAction
  case practiceSectionRenamePlaceholder
  case practiceSectionPickToneAction
  case practiceSectionMergeDeleteAction
  case practiceRestartSectionAccessibility
  case practiceWaveformAccessibility
  case practiceDragMarkerAccessibility
  case practiceBookmarksChip
  case practiceSaveBookmarkTitle
  case practiceSaveBookmarkSubtitle
  case practiceBookmarkCustomPlaceholder
  case practiceBookmarkRangeLoop
  case practiceBookmarkRangePosition
  case practiceBookmarkUpdateRange
  case practiceBookmarkRenameTitle
  case practiceBookmarkRenamePlaceholder
  case practiceBookmarkRenameAction
  case practiceBookmarkDeleteAction
  case bookmarkPresetIntro
  case bookmarkPresetVerse
  case bookmarkPresetPreChorus
  case bookmarkPresetChorus
  case bookmarkPresetBridge
  case bookmarkPresetSolo1
  case bookmarkPresetSolo2
  case bookmarkPresetOutro
  case practicePauseLoopAccessibility
  case practiceResumeLoopAccessibility
  case practiceClearAbAccessibility
  case practiceSetMarkerAccessibility
  case practicePitchAccessibility
  case practiceStemsAccessibility
  case practiceCountInShort
  case practiceCountInAccessibility
  case practiceKeepScreenOnAccessibility
  case practiceVideoMirrorAccessibility
  case practiceSpeedDownAccessibility
  case practiceSpeedResetAccessibility
  case practiceSpeedUpAccessibility
  case practiceBpmAccessibility
  case practicePitchTitle
  case practicePitchReadout
  case practicePitchDown1
  case practicePitchUp1
  case practicePitchOriginal
  case practicePitchResetOriginal
  case practiceStemsTitle
  case practiceStemsDownloading
  case practiceStemsCheckingModel
  case practiceStemsDecodingAudio
  case practiceStemsRunningInference
  case practiceStemsRetry
  case practiceStemsNeedModelTitle
  case practiceStemsNeedModelBody
  case practiceStemsDownloadAndSeparate
  case practiceStemsDownloadOnly
  case practiceStemsModelReadyTitle
  case practiceStemsModelReadyBody
  case practiceStemsStart
  case stemVocals
  case stemGuitar
  case stemBass
  case stemDrums
  case stemOther
  case stemMuteAccessibility
  case stemUnmuteAccessibility
  case stemSoloAccessibility
  case stemUnsoloAccessibility
  case practiceBpmUnknownHeader
  case practiceBpmDownbeatSuffix
  case practiceBpmMinus1Accessibility
  case practiceBpmPlus1Accessibility
  case practiceBpmTap
  case practiceBpmTapValue
  case practiceBpmAuto
  case practiceBpmBarSnap
  case practiceBpmAlignDownbeat
  case practiceBpmAlignHint
  case practiceDownbeatLabel
  case practiceDownbeatMinus1Beat
  case practiceDownbeatPlus1Beat
  case practiceDownbeatHalfBar

  // MARK: Settings, LAN Studio, Feedback, Metadata Editor & File Details
  case settingsTitle
  case settingsLibrarySection
  case settingsWebStudioTitle
  case settingsWebStudioSubtitle
  case settingsRunningBadge
  case settingsRescanOnLaunch
  case settingsAutoDetectBpm
  case settingsLibraryFooter
  case settingsCacheSection
  case settingsCacheTitle
  case settingsCacheUsed
  case settingsCacheCalculating
  case settingsCacheClearButton
  case settingsCacheConfirmTitle
  case settingsCacheConfirmMessage
  case settingsCacheConfirmPreviewTitle
  case settingsCacheConfirmSize
  case settingsCacheConfirmButton
  case settingsAboutSection
  case settingsVersion
  case settingsExportDiagnostics
  case settingsExportDiagnosticsSubtitle
  case settingsSendFeedback
  case studioEnableTitle
  case studioRunningStatus
  case studioStoppedStatus
  case studioOpenInBrowser
  case studioCopyLink
  case studioLinkCopiedBanner
  case studioHelpFooter
  case studioSecuritySection
  case studioPinPlaceholder
  case studioSavePin
  case studioPinClearedBanner
  case studioPinSavedBanner
  case studioPortLabel
  case studioApplyPort
  case studioPortRangeError
  case studioActivityLog
  case studioStartError
  case studioStoppedError
  case feedbackDefaultSummary
  case feedbackAttachmentSummary
  case feedbackEmailHeader
  case feedbackEmailInvalid
  case feedbackEmailFooter
  case feedbackSubjectHeader
  case feedbackSubjectPlaceholder
  case feedbackDetailsHeader
  case feedbackDetailsPlaceholder
  case feedbackAddImages
  case feedbackRemoveImageAccessibility
  case feedbackImagesFooter
  case feedbackIncludeDiagnostics
  case feedbackIncludeRecentLogs
  case feedbackIncludeRecentLogsFooter
  case feedbackGmailShareHint
  case feedbackGmailPreShareNote
  case feedbackNoMailApp
  case feedbackSendButton
  case feedbackSentBanner
  case feedbackSavedDraftBanner
  case feedbackSendFailedBanner
  case feedbackMailOpenedCopied
  case feedbackMailOpenedWithImages
  case feedbackNoMailCopied
  case feedbackCopiedOnly
  case metadataBackingSuffix
  case metadataRestoreDefault
  case metadataRestoredBanner
  case metadataBatchTitle
  case metadataSingleTitle
  case metadataChooseCover
  case metadataRevertCover
  case metadataBatchCoverHint
  case metadataFieldTitle
  case metadataFieldArtist
  case metadataFieldAlbum
  case metadataFieldAlbumArtist
  case metadataFieldYear
  case metadataFieldGenre
  case metadataFieldTrackNumber
  case metadataLockedTitle
  case metadataLockedTrackNumber
  case metadataOnlineSearching
  case metadataOnlineMatchButton
  case metadataKeepBackingToggle
  case metadataMatchesFound
  case metadataNoMatches
  case metadataOnlineHeader
  case metadataOnlineFooter
  case metadataTagsHeader
  case metadataBatchFooter
  case metadataFileHeader
  case metadataFileName
  case metadataFolder
  case metadataDuration
  case metadataSize
  case metadataFileDetailsButton
  case metadataPlaceholderLocked
  case metadataPlaceholderMixed
  case metadataImageReadError
  case metadataImageInvalidError
  case metadataSavedCoverFailedBanner
  case metadataSavedBanner
  case metadataCandidateSingle
  case metadataCandidateStaged
  case fileDetailsTitle
  case fileDetailsSectionFile
  case fileDetailsRelativePath
  case fileDetailsFileSize
  case fileDetailsModifiedAt
  case fileDetailsSectionMedia
  case fileDetailsSectionAudio
  case fileDetailsLoading
  case fileDetailsFormat
  case fileDetailsSampleRate
  case fileDetailsBitDepth
  case fileDetailsBitrate
  case fileDetailsChannels
  case fileDetailsResolution
  case fileDetailsSectionPractice
  case fileDetailsBpmUnset
  case fileDetailsMono
  case fileDetailsStereo
  case fileDetailsChannelsCount

  // MARK: Stem Engine & Model Manager Errors
  case stemModelDownloadFailedFallback
  case stemModelHttpStatus
  case stemModelInvalidFile
  case stemModelInstallFailed
  case stemErrModelNotReady
  case stemErrUnreadableAudio
  case stemErrDecodingFailed
  case stemErrEmptyAudio
  case stemErrInferenceFailed
  case stemErrWriteFailed
  case stemErrPcmIncomplete
  case stemErrCacheVerifyFailed
  case stemErrModelLoadFailed
  case stemErrUnsupportedAudioFormat
  case stemErrCreateConverterFailed
  case stemErrAllocBufferFailed
  case stemErrCreatePcmFailed
  case stemErrConverterFailed

  // MARK: LAN Web Studio (HTML + JS)
  case webTitle
  case webStatusConnecting
  case webTabTracks
  case webTabPlaylists
  case webTabPractice
  case webForgetPinTitle
  case webDropLead
  case webDropOr
  case webChooseFiles
  case webSearchPlaceholder
  case webFilterAll
  case webFilterAudio
  case webFilterVideo
  case webColTitle
  case webColAlbum
  case webColTime
  case webColAdded
  case webNewPlaylistPlaceholder
  case webPracticePlaylistCheckbox
  case webSelectPlaylistEmpty
  case webFilterTracksPlaceholder
  case webLoadInPlayer
  case webPresetHeading
  case webSpeedLabel
  case webPitchLabel
  case webLoopA
  case webLoopB
  case webSetA
  case webSetB
  case webLoopEnabled
  case webTargetRepeats
  case webSavePreset
  case webBrowserPreviewNote
  case webBookmarksHeading
  case webBookmarkPlaceholder
  case webAddAtAb
  case webAddAtPlayhead
  case webNothingPlaying
  case webPinTitle
  case webPinSubtitle
  case webPinUnlock
  case webPinWrong
  case webPinForgotten
  case webEditMetadataTitle
  case webFindOnline
  case webResetToTags
  case webAddToPlaylistTitle
  case webStatusFormat
  case webItemsCount
  case webNoMatches
  case webLibraryEmpty
  case webChipEdited
  case webChipVideo
  case webChipPractice
  case webChipMissing
  case webChipPreset
  case webPreviewTitle
  case webUploadQueued
  case webUploadUnsupported
  case webUploadAdded
  case webUploadSaved
  case webUploadErrorPrefix
  case webUploadNetworkError
  case webMustBeNumber
  case webSavedToast
  case webResetConfirm
  case webResetToast
  case webSearchingOnline
  case webNoCandidates
  case webAppliedToast
  case webNoPlaylistsYet
  case webAddedToPlaylistToast
  case webNoPlaylistsShort
  case webPlaylistItemsSummary
  case webFindTrackPlaceholder
  case webMoveUpTitle
  case webMoveDownTitle
  case webCopyPresetTitle
  case webClearPresetTitle
  case webEmptyPlaylist
  case webDeletePlaylistConfirm
  case webNoSavedPresetToast
  case webPresetCopiedToast
  case webChooseTrackPlaceholder
  case webLoopMarkerFormatError
  case webChooseTrackFirstError
  case webLoadTrackFirstError
  case webPresetSavedToast
  case webPresetClearedToast
  case webPresetResetToast
  case webJumpTitle
  case webUseAsLoopTitle
  case webNoBookmarksYet
  case webDefaultCueLabel
  case webSetLoopAFirstError
  case webOfflineStatus
  case webMissingTrack
  case webErrLoopOrder
  case webErrLoopTooShort
  case webErrLoopNeedsAB
  case webErrUnsupportedFileType
  case webErrTooManyFiles
  case webErrMetadataLookupUnavailable

  // MARK: Guitar Tone Studio (NAM + IR + TONE3000)
  case toneHeaderTitle
  case toneLiveOn
  case toneLiveOff
  case toneNoInterfaceShort
  case toneFeedbackGuardTitle
  case toneFeedbackGuardMessage
  case toneMicPermissionDenied
  case toneTunerTitle
  case toneTunerMute
  case toneTunerInTune
  case toneTunerWaiting
  case tonePresetUnsaved
  case tonePresetSavedHint
  case tonePresetSaveAs
  case tonePresetSaveAsPlaceholder
  case tonePresetRevert
  case tonePresetRevertShort
  case tonePresetRevertedBanner
  case tonePresetResetFactory
  case tonePresetDeleteConfirmTitle
  case tonePresetDeleteConfirmMsg
  case tonePresetSavedBanner
  case tonePresetPickerTitle
  case tonePresetTabBuiltIn
  case tonePresetTabCustom
  case tonePresetBuiltInBadge
  case tonePresetCustomBadge
  case tonePresetBuiltInReadOnlyHint
  case tonePresetBuiltInUnsaved
  case tonePresetSaveAsShort
  case tonePresetPickerBuiltInNotice
  case tonePresetCustomEmptyTitle
  case tonePresetCustomEmptyHint
  case tonePresetSaveCurrentAsCustom
  case tonePresetActiveBadge
  case toneBlockGate
  case toneBlockDrive
  case toneBlockNam
  case toneBlockCab
  case toneBlockEq
  case toneBlockSpace
  case toneGateTitle
  case toneGateThreshold
  case toneGateRelease
  case toneCalibrateLink
  case toneDriveTitle
  case toneDriveModeTS808
  case toneDriveModeBD2
  case toneDriveModeRAT
  case toneDriveModeCleanBoost
  case toneDriveModePedalNam
  case toneDriveAmount
  case toneDriveTone
  case toneDriveLevel
  case tonePedalNamInput
  case tonePedalNamMix
  case tonePedalNamTone
  case toneGearStagesHeader
  case toneFamilyStageCount
  case tonePickBuiltInPedal
  case toneNamTitle
  case tonePickBuiltInAmp
  case toneOpenTone3000
  case toneImportLocalFile
  case toneInputTrim
  case toneOutputLevel
  case toneSlimQuality
  case toneCabTitle
  case toneCabFullRigHint
  case tonePickBuiltInIr
  case toneCabHpf
  case toneCabLpf
  case toneCabSteepLpf
  case toneCabLevel
  case toneEqTitle
  case toneEqBass
  case toneEqMid
  case toneEqTreble
  case toneEqPresence
  case toneCompEnable
  case toneCompThreshold
  case toneCompRatio
  case toneSpaceTitle
  case toneDelayEnable
  case toneDelayPingPong
  case toneDelaySyncBpm
  case toneDelayTime
  case toneDelayFeedback
  case toneDelayTone
  case toneDelayMix
  case toneReverbEnable
  case toneReverbDecay
  case toneReverbDamping
  case toneReverbMix
  case toneAuditionTitle
  case toneAuditionSubtitle
  case toneAuditionStop
  case toneAuditionJRock
  case toneAuditionLead
  case toneAuditionBlues
  case toneAuditionClean
  case toneAuditionRecord
  case toneAuditionStopRec
  case toneAuditionPlayRec
  case toneIoSheetTitle
  case toneIoRouteHeader
  case toneIoInterfacePresets
  case toneIoChannelHeader
  case toneIoBufferHeader
  case toneIoDbuHeader
  case toneIoCalibrateNamToggle
  case toneIoSpeakerOverride
  case toneAssetPickerAmpTitle
  case toneAssetPickerPedalTitle
  case toneAssetPickerIrTitle
  case toneAssetSectionBuiltIn
  case toneAssetSectionCustom
  case tone3000Title
  case tone3000Connected
  case tone3000SetupTitle
  case tone3000SetupSubtitle
  case tone3000KeyPlaceholder
  case tone3000CopyRedirect
  case tone3000SignIn
  case tone3000SignOut
  case tone3000WebPicker
  case tone3000SearchPlaceholder
  case tone3000FeedTrending
  case tone3000FeedLatest
  case tone3000FeedFavorites
  case tone3000FeedDownloaded
  case tone3000LoadVariant
  case tone3000Downloading
  case tone3000QuickSearchHeader
  case tone3000DownloadPack
  case tone3000DownloadingPackProgress
  case tone3000PackLoadedBanner
  case tonePracticeGuitarOn
  case tonePracticeGuitarOff
  case tonePracticePanelTitle
  case tonePracticeOpenStudio
  case tonePracticeGuitarLevel
  case tonePracticeBackingLevel
  case tonePracticeBindTrack
  case tonePracticeBoundBanner
  case tonePracticeUnboundBanner
  case tonePresetExportCurrent
  case tonePresetExportAll
  case tonePresetImportFile
  case tonePresetImportedBanner
  case toneArrangementTitle
  case toneArrangementAutoSwitch
  case toneArrangementAddSection
  case toneArrangementSectionPlaceholder
  case toneArrangementEmptyHint
  case toneArrangementExport
  case toneArrangementImport
  case toneArrangementImportedBanner
  case toneArrangementAddedBanner
  case toneArrangementDeleteSection
  case toneRouteWiredShort
  case toneFilterAll
  case toneFilterAmp
  case toneFilterFullRig
  case toneFilterPedal
  case toneFilterIR
  case toneErrFileTooLarge
  case toneErrUnsupportedToneFile
  case toneErrUnsupportedSchema
}

/// Thread-safe, zero-restart localization lookup backed by complete `zh`, `en`, `ja` tables.
public enum L10n {
  private static let lock = NSLock()
  private static var _language: AppLanguage = .system
  private static var _preferredLanguagesOverride: [String]?

  /// Current user language preference (`.system` by default).
  public static var language: AppLanguage {
    lock.withLock { _language }
  }

  /// Active resolved UI language (`.zh`, `.en`, or `.ja`).
  public static var resolvedLanguage: ResolvedLanguage {
    let (lang, override) = lock.withLock { (_language, _preferredLanguagesOverride) }
    return lang.resolved(preferredLanguages: override ?? Locale.preferredLanguages)
  }

  public static func setLanguage(_ language: AppLanguage) {
    lock.withLock { _language = language }
  }

  /// Overrides `Locale.preferredLanguages` for deterministic unit tests (pass `nil` to restore).
  public static func setPreferredLanguagesOverride(_ languages: [String]?) {
    lock.withLock { _preferredLanguagesOverride = languages }
  }

  /// Returns the localized string for `key` in `language` (defaults to the active language).
  public static func t(_ key: L10nKey, language: ResolvedLanguage? = nil) -> String {
    let lang = language ?? resolvedLanguage
    return table(for: lang)[key] ?? en[key] ?? key.rawValue
  }

  /// Formats a localized template string using `String(format:locale:arguments:)`.
  public static func f(
    _ key: L10nKey, language: ResolvedLanguage? = nil, _ args: CVarArg...
  ) -> String {
    let lang = language ?? resolvedLanguage
    let template = t(key, language: lang)
    return String(
      format: template, locale: Locale(identifier: lang.localeIdentifier), arguments: args)
  }

  public static func table(for language: ResolvedLanguage) -> [L10nKey: String] {
    switch language {
    case .zh: return zh
    case .en: return en
    case .ja: return ja
    }
  }

  // MARK: - Simplified Chinese (`zh`)

  public static let zh: [L10nKey: String] = [
    // Common
    .cancel: "取消",
    .save: "保存",
    .done: "完成",
    .ok: "好",
    .close: "关闭",
    .create: "创建",
    .add: "添加",
    .remove: "移除",
    .delete: "删除",
    .rename: "重命名",
    .reset: "重置",
    .retry: "重试",
    .apply: "应用",
    .play: "播放",
    .pause: "暂停",
    .unknown: "未知",
    .more: "更多",

    // Language settings
    .settingsLanguageSection: "语言",
    .settingsLanguageTitle: "界面语言",
    .settingsLanguageFooter: "立即生效，无需重启应用；同时同步应用于局域网网页管理台。",
    .languageSystem: "跟随系统",

    // Root tabs & notices
    .tabLibrary: "媒体库",
    .tabPlaylists: "播放列表",
    .tabTone: "音色",
    .playbackNoticeTitle: "播放提示",

    // Library tabs & headers
    .libraryTabFolders: "文件夹",
    .libraryTabAlbums: "专辑",
    .libraryTabArtists: "歌手",
    .libraryTabVideos: "视频",
    .librarySettingsAccessibility: "设置",
    .libraryScanning: "正在扫描…",
    .libraryBatchProgress: "批量补全 %d/%d",
    .libraryRootFoldersHeader: "已添加的文件夹 (%d) · 层级目录",
    .libraryFlatFoldersHeader: "平铺视图 · %d 个文件夹",
    .libraryRootBreadcrumb: "根目录",
    .libraryEmptyFoldersTitle: "只扫描你指定的本地文件夹",
    .libraryEmptyFoldersMessage:
      "点右下角按钮从「文件」应用、iCloud 云盘或 USB 存储添加文件夹，也可在「设置 › 局域网网页管理台」中从电脑上传。",
    .libraryEmptyFlatTitle: "暂无文件",
    .libraryEmptyFlatMessage: "点右下角按钮添加本地文件夹。",
    .libraryEmptyFolderSingle: "此文件夹为空",
    .libraryEmptyVideosTitle: "暂无视频",
    .libraryEmptyFilesTitle: "暂无文件",
    .libraryEmptyTracksMessage:
      "在「文件夹」中添加本地文件夹，或在「设置 › 局域网网页管理台」中从电脑上传。练习文件夹与「不自动归类」文件夹中的文件不会显示在这里。",
    .libraryEmptyAlbumsTitle: "暂无专辑",
    .libraryEmptyAlbumsMessage: "专辑根据标签自动归类；练习文件夹与「不自动归类」文件夹中的文件不会出现在这里。",
    .libraryEmptyArtistsTitle: "暂无歌手",
    .libraryEmptyArtistsMessage: "歌手根据标签自动归类；练习文件夹与「不自动归类」文件夹中的文件不会出现在这里。",
    .libraryAddFolderAccessibility: "添加文件夹",
    .libraryFolderMenuAccessibility: "文件夹菜单",
    .libraryCurrentFolderMenuAccessibility: "当前文件夹菜单",
    .librarySubfolderMenuAccessibility: "子文件夹菜单",
    .libraryBackParentAccessibility: "返回上级目录",
    .libraryToggleTreeToFlatAccessibility: "当前层级目录树，点击切换平铺视图",
    .libraryToggleFlatToTreeAccessibility: "当前平铺视图，点击切换层级目录树",
    .libraryDocumentsRootName: "本机 · Play",

    // Sort orders & unknown metadata fallbacks
    .sortTitle: "标题",
    .sortArtist: "歌手",
    .sortAlbum: "专辑",
    .sortRecentlyAdded: "最近添加",
    .sortDuration: "时长",
    .sortBpm: "BPM",
    .unknownAlbum: "未知专辑",
    .unknownArtist: "未知歌手",
    .untitledPlaylist: "未命名",

    // Badges & folder rules
    .badgePractice: "练习",
    .badgePracticeFolder: "练习文件夹",
    .badgeExcludedFromGrouping: "不自动归类",
    .badgeOffline: "未挂载",
    .folderBannerPractice: "当前为练习文件夹：点播任意曲目或视频将自动展开练习工作台",
    .folderBannerExcluded: "当前文件夹已开启「不自动归类」：此目录下的文件不会显示在专辑、歌手、视频中",
    .folderActionSetPractice: "设为练习文件夹",
    .folderActionUnsetPractice: "取消练习文件夹",
    .folderActionPracticeInheritedSubtitle: "当前已继承自上级练习规则",
    .folderActionPracticeSubtitle: "点播文件夹内曲目将自动展开练习工作台",
    .folderActionSetExclude: "设为不自动归类",
    .folderActionUnsetExclude: "取消不自动归类",
    .folderActionExcludeSubtitle: "排除在专辑、歌手与视频标签之外",
    .folderActionAddAllToPlaylist: "全部添加到播放列表",
    .folderActionAddAllSubtitle: "将 %d 个媒体加入列表",
    .folderActionEmptySubtitle: "文件夹为空",
    .folderActionCancelBatch: "取消批量补全 (%d/%d)",
    .folderActionBatchAutoMatch: "批量自动补全标签与封面",
    .folderActionBatchAutoMatchSubtitle: "免密钥联网匹配 MusicBrainz / iTunes",
    .folderActionBatchEdit: "批量编辑标签",
    .folderActionRescanRoot: "增量重新扫描",
    .folderActionRemoveRoot: "移除此根文件夹",
    .folderActionRemoveRootSubtitle: "仅移除媒体库索引，绝不删除物理文件",
    .folderRemoveConfirmTitle: "移除「%@」？",
    .folderRemoveConfirmMessage: "仅从 Play 媒体库索引移除，绝不会删除设备或存储盘上的任何物理文件。",
    .folderRemoveConfirmButton: "移除索引",
    .folderRemovedBanner: "已移除「%@」",
    .swipePractice: "练习",
    .swipeUnsetPractice: "取消练习",
    .swipeRemove: "移除",
    .swipeRescan: "扫描",
    .swipeTags: "标签",
    .swipeRename: "重命名",
    .swipeDelete: "删除",

    // Counts & metadata displays
    .mediaCount: "%d 个媒体",
    .subfolderStatsWithSubs: "%d 首媒体 · %d 个子文件夹",
    .subfolderStatsOnlyMedia: "%d 首媒体",
    .tracksCountShort: "%d 首",
    .filesCountShort: "%d 个文件",
    .albumTracksSummary: "%d 首 · %@",
    .artistAlbumsTracksSummary: "%d 张专辑 · %d 首",
    .artistAlbumsHeader: "专辑",
    .artistSongsHeader: "歌曲 (%d)",
    .albumMenuAccessibility: "专辑菜单",
    .albumPlayAll: "全部播放",
    .albumPracticePlay: "练习播放",
    .albumAutoIdentifyTitle: "自动联网识别全部曲目",
    .albumAutoIdentifySubtitle: "免密钥检索 MusicBrainz / iTunes / LRCLIB，一键补齐标题、专辑与高清封面",
    .albumCancelBatch: "取消批量补全",
    .albumBatchAutoMatch: "批量自动联网补全",
    .albumBatchEdit: "批量编辑专辑标签",
    .addAllToPlaylistTitle: "添加到播放列表",
    .addToPlaylistSelectedCount: "已选择 %d 个媒体文件",
    .addToPlaylistMenuLabel: "加入播放列表或练习列表",
    .newPlaylistAction: "新建播放列表",
    .newPlaylistEllipsis: "新建播放列表…",
    .newPracticePlaylistAction: "新建练习列表",
    .newPracticePlaylistEllipsis: "新建练习列表…",
    .practicePlaylistPrefix: "练习 · %@",
    .trackMenuEditTags: "编辑标签信息",
    .trackMenuDetectBpm: "检测 BPM",

    // Playlists
    .playlistTabAll: "全部",
    .playlistTabPractice: "练习列表",
    .playlistTabBookmarks: "含段落书签",
    .playlistExportM3u8: "导出 .m3u8",
    .playlistFabAccessibility: "新建播放列表或练习列表",
    .playlistMenuAccessibility: "播放列表菜单",
    .playlistItemMenuAccessibility: "曲目菜单",
    .playlistNewTitle: "新建播放列表",
    .playlistNewSubtitle: "创建普通歌单或支持速度、移调与 A-B 段落记忆的练习列表",
    .playlistNewWithFilesSubtitle: "将加入 %d 个文件",
    .playlistNewWithFilesPracticeSubtitle: "将加入 %d 个文件，播放时自动开启练习模式",
    .playlistNewPlaceholder: "例如：本周乐队排练曲目",
    .playlistTogglePracticeTitle: "设为练习列表",
    .playlistTogglePracticeSubtitle: "播放时自动展开练习工作台",
    .playlistCreatedBanner: "已创建「%@」",
    .playlistRenameTitle: "重命名播放列表",
    .playlistRenameSubtitle: "修改列表显示名称",
    .playlistRenamePlaceholder: "列表名称",
    .playlistRenamedBanner: "已重命名为「%@」",
    .playlistDeleteTitle: "删除「%@」？",
    .playlistDeleteMessage: "只删除播放列表本身，不会删除任何媒体文件。",
    .playlistDeleteSubtitle: "仅移除列表，保留媒体文件",
    .playlistDeleteButton: "删除列表",
    .playlistDeletedBanner: "已删除「%@」",
    .playlistSwitchToNormal: "切换为普通播放列表",
    .playlistSetAsPractice: "设为练习列表",
    .playlistSwitchPracticeSubtitle: "点播列表内曲目时自动展开练习工作台",
    .playlistEmptyPracticeTitle: "暂无练习列表",
    .playlistEmptyAllTitle: "暂无播放列表",
    .playlistEmptyMessage: "练习列表会为每首曲目记住速度、音高与 A-B 段落，点播时自动展开练习工作台。点右下角 + 新建。",
    .playlistItemsCount: "%d 首音视频",
    .playlistItemsWithBookmarks: "%d 首音视频 · 含 %d 个段落书签",
    .playlistItemsNormalSuffix: "%d 首音视频 · 普通播放列表",
    .playlistItemsPracticeSuffix: "%d 首音视频 · 练习列表",
    .playlistChipSemitones: "%+.0f 半音",
    .playlistChipAbPreset: "A-B 预设",
    .playlistBookmarksEmptyTitle: "暂无段落书签",
    .playlistBookmarksEmptyMessage: "暂无已保存的 A-B 段落书签。在播放页展开「练习模式」设好 A/B 点后保存书签即可在此处一键直达。",
    .playlistTrackCuesCount: "%@ · %d 个段落",
    .playlistDeletedEmptyTitle: "播放列表已删除",
    .playlistDetailPracticeModeTitle: "练习列表模式",
    .playlistDetailPracticeModeSubtitle: "播放列表内任意音频或教学视频时自动展开练习工作台",
    .playlistDetailAddTracks: "添加曲目",
    .playlistDetailEmptyTitle: "列表还没有曲目",
    .playlistDetailEmptyMessage: "点击上方「添加曲目」从媒体库挑选音频或教学视频。",
    .playlistDetailRemovedTrackBanner: "已从列表移除「%@」",
    .playlistDetailMissingFile: "文件缺失（文件夹离线）",
    .playlistDetailAddTracksMenu: "添加曲目或视频",
    .playlistDetailMoveUp: "上移一位",
    .playlistDetailMoveDown: "下移一位",
    .playlistDetailResetPreset: "重置练习预设",
    .playlistDetailRemoveFromList: "从列表移除",
    .trackPickerPlaceholder: "筛选曲目或视频…",
    .trackPickerTitle: "添加音频或教学视频",
    .trackPickerAddCount: "添加 (%d)",

    // AppModel banners & diagnostics
    .bannerOfflineRoots: "离线：%@",
    .bannerAddedFolder: "已添加「%@」",
    .bannerAddFolderFailed: "无法添加文件夹：%@",
    .bannerRescannedRoot: "已重新扫描「%@」：%d 个更新",
    .bannerFolderPracticeOn: "已设为练习文件夹",
    .bannerFolderPracticeOff: "已取消练习文件夹",
    .bannerFolderExcludeOn: "已设为不自动归类",
    .bannerFolderExcludeOff: "已取消不自动归类",
    .bannerBpmNotDetected: "「%@」未检测到稳定节拍，可尝试点拍手动测速",
    .bannerCandidateApplied: "已更新「%@」",
    .bannerBatchUpdatedTags: "已批量更新 %d 个文件的标签",
    .bannerBatchMatchDone: "批量补全完成：%d/%d 个文件已匹配",
    .bannerCachesCleared: "已清理本地缓存",
    .bannerAddedToPlaylist: "已加入「%@」",
    .bannerAddedTracksToPlaylist: "已将 %d 个文件加入「%@」",
    .bannerBookmarkSaved: "已保存段落书签「%@」",
    .bannerBookmarkUpdated: "已用当前 A-B 更新「%@」",
    .diagnosticsHeader: "诊断信息 (Play iOS)",
    .diagnosticsAppLine: "应用：Play iOS %@ (%@)",
    .diagnosticsDeviceLine: "设备：%@ iOS %@",
    .diagnosticsLibraryLine: "媒体库：%d 个文件，%d 个目录，%d 个播放列表，%d 条目录规则",
    .diagnosticsNowPlayingLine: "当前播放：%@ [%@]",
    .diagnosticsPracticeLine: "练习模式：%@，速度 %.2fx，移调 %+.2f，循环 %@",
    .diagnosticsStemsLine: "分轨：%@，原声混音=%@",
    .diagnosticsOn: "开启",
    .diagnosticsOff: "关闭",
    .diagnosticsReady: "就绪",
    .diagnosticsNone: "无",

    // Repeat modes & playback
    .repeatAll: "列表循环",
    .repeatOne: "单曲循环",
    .repeatOff: "顺序播完即停",
    .playbackPracticeLooping: "A-B 循环中",
    .playbackStemMixActive: "分轨混音",
    .playbackStemDownloadFailed: "模型下载失败：%@",
    .playbackStemCacheCorrupt: "分轨缓存损坏，请重试",
    .practiceVideoAudioUnavailable: "此视频没有可处理的音轨，分轨与变调不可用",
    .playbackTrackUnavailable: "「%@」不可用（文件夹离线？）",
    .playbackCustomVideoDecodeFailed: "无法解码「%@」（%@ 视频）",
    .playbackVideoPlayFailed: "无法播放「%@」：%@",
    .playbackUnsupportedVideoFormat: "不支持的视频格式",
    .miniPlayerNextAccessibility: "下一首",

    // Now Playing & Lyrics & Queue & Sleep Timer
    .nowPlayingTitle: "正在播放",
    .nowPlayingPracticeExitPill: "练习模式 · 点击退出",
    .nowPlayingEmptyTitle: "暂无播放",
    .nowPlayingEmptyMessage: "在媒体库中选择曲目或视频。",
    .nowPlayingCollapseAccessibility: "收起",
    .nowPlayingFullscreenAccessibility: "全屏",
    .nowPlayingSleepTimer: "睡眠定时",
    .nowPlayingQueueTitle: "当前播放队列",
    .nowPlayingVideoSeekMode: "视频循环寻帧",
    .nowPlayingVideoSeekAuto: "自动极速",
    .nowPlayingVideoSeekPrecise: "强制精准帧",
    .nowPlayingFileDetails: "文件详情",
    .nowPlayingShowLyricsAccessibility: "显示歌词",
    .nowPlayingHideLyricsAccessibility: "隐藏歌词",
    .nowPlayingLyricsPill: "词",
    .nowPlayingShuffleOnAccessibility: "随机播放：开",
    .nowPlayingShuffleOffAccessibility: "随机播放：关",
    .nowPlayingPreviousAccessibility: "上一首",
    .nowPlayingEnterPracticeAccessibility: "进入练习模式",
    .nowPlayingCountInActive: "预备中",
    .nowPlayingCountInBadge: "4拍预备",
    .nowPlayingRestartFromAAccessibility: "回到 A 点（双击回到开头）",
    .nowPlayingRewind5sAccessibility: "后退 5 秒",
    .nowPlayingForward5sAccessibility: "前进 5 秒",
    .nowPlayingProgressAccessibility: "播放进度",
    .videoZoomReset: "%.1fx · 重置",
    .videoMirrorBadge: "镜像",
    .videoSurfaceAccessibility: "视频画面，双指缩放，单击播放或暂停",
    .videoExitFullscreenAccessibility: "退出全屏",
    .lyricsEmpty: "暂无歌词",
    .lyricsFetchButton: "从 LRCLIB 免密钥获取同步歌词",
    .lyricsNotFound: "LRCLIB 未找到这首歌的歌词",
    .lyricsFetchFailed: "获取失败：%@",
    .sleepRemainingNotice: "将在约 %d 分钟后暂停",
    .sleepAfterTrackNotice: "将在当前曲目播完后暂停",
    .sleepMinutesOption: "%d 分钟",
    .sleepAfterCurrentTrack: "播完当前曲目后暂停",
    .sleepTurnOff: "关闭睡眠定时",

    // Practice Deck
    .practiceBarsInteger: "%d小节",
    .practiceBarsSingular: "1小节",
    .practiceBarsDecimal: "%.1f小节",
    .practiceLoopNone: "未设 A-B 循环",
    .practiceLoopWaitingB: "A %@ · 待设 B 点",
    .practiceLoopPassCount: " · 第%d遍",
    .practiceLoopSuspended: " · 已暂停",
    .practiceLoopModeOff: "不循环",
    .practiceLoopModeTrack: "单曲",
    .practiceLoopModeSection: "分段",
    .practiceLoopModeOffFull: "不循环",
    .practiceLoopModeTrackFull: "循环单曲",
    .practiceLoopModeSectionFull: "循环当前分段",
    .practiceLoopSectionShort: "循环分段",
    .practiceLoopTrackShort: "循环单曲",
    .practiceSplitSectionShort: "分割",
    .practiceSplitSectionHere: "在当前位置分割",
    .practiceSplitDisabledHint: "开头、结尾及已有分割线附近不可添加分割符",
    .practiceSplitAddedBanner: "已在 %@ 处添加分割符（%@）",
    .practiceSectionRenameAction: "重命名分段",
    .practiceSectionRenamePlaceholder: "例如：前奏 / 主歌 / 副歌 / 独奏",
    .practiceSectionPickToneAction: "选择此分段音色",
    .practiceSectionMergeDeleteAction: "合并并删除此分段",
    .practiceRestartSectionAccessibility: "回到当前分段开头（双击回到曲首）",
    .practiceWaveformAccessibility: "波形进度",
    .practiceDragMarkerAccessibility: "拖动 %@ 点",
    .practiceBookmarksChip: "段落书签",
    .practiceSaveBookmarkTitle: "保存段落书签",
    .practiceSaveBookmarkSubtitle: "单手点选预设即刻保存",
    .practiceBookmarkCustomPlaceholder: "自定义名称",
    .practiceBookmarkRangeLoop: "保存当前 A-B：%@ – %@",
    .practiceBookmarkRangePosition: "保存当前位置：%@",
    .practiceBookmarkUpdateRange: "用当前 A-B 更新范围",
    .practiceBookmarkRenameTitle: "重命名段落书签",
    .practiceBookmarkRenamePlaceholder: "书签名称",
    .practiceBookmarkRenameAction: "重命名书签",
    .practiceBookmarkDeleteAction: "删除书签",
    .bookmarkPresetIntro: "前奏",
    .bookmarkPresetVerse: "主歌",
    .bookmarkPresetPreChorus: "导歌",
    .bookmarkPresetChorus: "副歌",
    .bookmarkPresetBridge: "桥段",
    .bookmarkPresetSolo1: "独奏 1",
    .bookmarkPresetSolo2: "独奏 2",
    .bookmarkPresetOutro: "尾奏",
    .practicePauseLoopAccessibility: "暂停循环",
    .practiceResumeLoopAccessibility: "恢复循环",
    .practiceClearAbAccessibility: "清除 A-B",
    .practiceSetMarkerAccessibility: "设置 %@ 点",
    .practicePitchAccessibility: "移调",
    .practiceStemsAccessibility: "AI 五轨分离",
    .practiceCountInShort: "4拍",
    .practiceCountInAccessibility: "4拍预备",
    .practiceKeepScreenOnAccessibility: "屏幕常亮",
    .practiceVideoMirrorAccessibility: "视频镜像",
    .practiceSpeedDownAccessibility: "减速 5%",
    .practiceSpeedResetAccessibility: "速度 %.2f 倍，点按恢复 1.00x",
    .practiceSpeedUpAccessibility: "加速 5%",
    .practiceBpmAccessibility: "BPM %@",
    .practicePitchTitle: "移调（保持速度）",
    .practicePitchReadout: "%+d 半音 %+d 音分",
    .practicePitchDown1: "-1 半音",
    .practicePitchUp1: "+1 半音",
    .practicePitchOriginal: "原调 (0 半音)",
    .practicePitchResetOriginal: "恢复原调",
    .practiceStemsTitle: "HTDemucs 五轨伴奏分离",
    .practiceStemsDownloading: "正在下载 HTDemucs 6s 模型… %d%%",
    .practiceStemsCheckingModel: "正在检查模型…",
    .practiceStemsDecodingAudio: "正在解码音频…",
    .practiceStemsRunningInference: "正在 AI 分轨推理 (段 %d/%d)…",
    .practiceStemsRetry: "重试 AI 分离",
    .practiceStemsNeedModelTitle: "需先下载 Meta HTDemucs 6s 离线分轨模型 (~105 MB)",
    .practiceStemsNeedModelBody: "模型只需下载一次，之后所有分轨均在本机离线完成。分离后可单独调节人声、吉他、贝斯、鼓与其他声部的音量。",
    .practiceStemsDownloadAndSeparate: "下载模型并分离",
    .practiceStemsDownloadOnly: "仅下载模型",
    .practiceStemsModelReadyTitle: "HTDemucs 6s 模型已就绪",
    .practiceStemsModelReadyBody: "一键把当前曲目分离为人声、吉他、贝斯、鼓、其他五轨，结果缓存在本机，下次打开即用。",
    .practiceStemsStart: "开始 AI 五轨分离",
    .stemVocals: "人声",
    .stemGuitar: "吉他",
    .stemBass: "贝斯",
    .stemDrums: "鼓",
    .stemOther: "其他",
    .stemMuteAccessibility: "静音%@",
    .stemUnmuteAccessibility: "取消静音%@",
    .stemSoloAccessibility: "独奏%@",
    .stemUnsoloAccessibility: "取消独奏%@",
    .practiceBpmUnknownHeader: "BPM 未知 · 点按「点拍」或「自动」",
    .practiceBpmDownbeatSuffix: " · 第1拍 %@",
    .practiceBpmMinus1Accessibility: "BPM 减 1",
    .practiceBpmPlus1Accessibility: "BPM 加 1",
    .practiceBpmTap: "点拍",
    .practiceBpmTapValue: "点拍 %.0f",
    .practiceBpmAuto: "自动",
    .practiceBpmBarSnap: "小节对齐",
    .practiceBpmAlignDownbeat: "对齐第1拍",
    .practiceBpmAlignHint: "在第1拍处点按，波形小节刻度将以此为准",
    .practiceDownbeatLabel: "第1拍:",
    .practiceDownbeatMinus1Beat: "-1拍",
    .practiceDownbeatPlus1Beat: "+1拍",
    .practiceDownbeatHalfBar: "±2拍",

    // Settings, LAN Studio, Feedback, Metadata Editor & File Details
    .settingsTitle: "设置",
    .settingsLibrarySection: "本地媒体库与无线连接",
    .settingsWebStudioTitle: "局域网网页管理台",
    .settingsWebStudioSubtitle: "通过 Wi-Fi 上传曲目、编辑标签与练习标记",
    .settingsRunningBadge: "运行中",
    .settingsRescanOnLaunch: "启动时后台增量刷新已添加目录",
    .settingsAutoDetectBpm: "后台自动检测 BPM",
    .settingsLibraryFooter: "添加或移除媒体库目录请前往「文件夹」页。",
    .settingsCacheSection: "本地缓存",
    .settingsCacheTitle: "清理本地封面、波形与分轨缓存",
    .settingsCacheUsed: "已占用 %@",
    .settingsCacheCalculating: "正在计算…",
    .settingsCacheClearButton: "清理",
    .settingsCacheConfirmTitle: "清理本地缓存？",
    .settingsCacheConfirmMessage: "媒体文件本身不会被删除；封面、波形与分轨会在需要时重新生成。",
    .settingsCacheConfirmPreviewTitle: "封面、波形与分轨缓存",
    .settingsCacheConfirmSize: "当前占用 %@",
    .settingsCacheConfirmButton: "清理缓存",
    .settingsAboutSection: "关于与反馈",
    .settingsVersion: "版本",
    .settingsExportDiagnostics: "导出诊断日志",
    .settingsExportDiagnosticsSubtitle: "包含最近 10 分钟音频、吉他与卡顿监测日志",
    .settingsSendFeedback: "发送反馈给 Agent",
    .studioEnableTitle: "启用网页管理台",
    .studioRunningStatus: "局域网服务运行中",
    .studioStoppedStatus: "关闭状态",
    .studioOpenInBrowser: "在电脑浏览器中打开",
    .studioCopyLink: "复制链接",
    .studioLinkCopiedBanner: "已复制链接",
    .studioHelpFooter: "同一 Wi-Fi 下的电脑可拖拽上传、试听、编辑标签与练习标记。传输期间请保持 Play 在前台。",
    .studioSecuritySection: "安全与端口",
    .studioPinPlaceholder: "访问 PIN（可选）",
    .studioSavePin: "保存 PIN",
    .studioPinClearedBanner: "已关闭 PIN",
    .studioPinSavedBanner: "已保存 PIN",
    .studioPortLabel: "端口",
    .studioApplyPort: "应用端口",
    .studioPortRangeError: "端口需在 1024–65535 之间",
    .studioActivityLog: "活动记录",
    .studioStartError: "无法在端口 %d 启动网页管理台：%@",
    .studioStoppedError: "网页管理台已停止：%@",
    .feedbackDefaultSummary: "使用反馈",
    .feedbackAttachmentSummary: "图片反馈",
    .feedbackEmailHeader: "Agent 反馈邮箱",
    .feedbackEmailInvalid: "邮箱格式不正确",
    .feedbackEmailFooter: "仅保存在本机，用于接收反馈的 Agent 邮箱。",
    .feedbackSubjectHeader: "标题",
    .feedbackSubjectPlaceholder: "一句话描述问题或建议",
    .feedbackDetailsHeader: "问题描述",
    .feedbackDetailsPlaceholder: "复现步骤、期望结果、实际表现…",
    .feedbackAddImages: "添加图片",
    .feedbackRemoveImageAccessibility: "移除图片",
    .feedbackImagesFooter: "最多 6 张截图，将作为邮件附件发送。",
    .feedbackIncludeDiagnostics: "附上播放与媒体库诊断信息",
    .feedbackIncludeRecentLogs: "附带最近约 10 分钟诊断日志",
    .feedbackIncludeRecentLogsFooter: "日志仅暂存于内存，日常不写入磁盘；发送时会自动脱敏密码与令牌。",
    .feedbackGmailShareHint: "已复制接收邮箱，请在分享面板中选择 Gmail，粘贴收件人并确认主题。",
    .feedbackGmailPreShareNote: "未配置系统邮箱时将通过分享面板发送，点击发送后会自动复制接收邮箱，请在 Gmail 中粘贴收件人。",
    .feedbackNoMailApp: "未能打开邮件应用，请安装 Gmail 或配置系统邮箱。",
    .feedbackSendButton: "发送",
    .feedbackSentBanner: "反馈已发送，感谢！",
    .feedbackSavedDraftBanner: "已保存为草稿",
    .feedbackSendFailedBanner: "发送失败，请稍后再试",
    .feedbackMailOpenedCopied: "已打开邮件应用，内容也已复制",
    .feedbackMailOpenedWithImages: "已打开邮件应用；图片请手动添加（内容已复制）",
    .feedbackNoMailCopied: "未找到邮件应用，反馈内容已复制到剪贴板",
    .feedbackCopiedOnly: "反馈内容已复制到剪贴板",
    .metadataBackingSuffix: "(伴奏)",
    .metadataRestoreDefault: "恢复默认标签",
    .metadataRestoredBanner: "已恢复「%@」的原始标签",
    .metadataBatchTitle: "批量编辑标签（%d 个文件）",
    .metadataSingleTitle: "编辑标签",
    .metadataChooseCover: "选择封面图片",
    .metadataRevertCover: "撤销封面更改",
    .metadataBatchCoverHint: "封面将应用到全部 %d 个文件",
    .metadataFieldTitle: "标题",
    .metadataFieldArtist: "歌手",
    .metadataFieldAlbum: "专辑",
    .metadataFieldAlbumArtist: "专辑歌手",
    .metadataFieldYear: "年份",
    .metadataFieldGenre: "流派",
    .metadataFieldTrackNumber: "轨号",
    .metadataLockedTitle: "标题（批量编辑时锁定）",
    .metadataLockedTrackNumber: "轨号（批量编辑时锁定）",
    .metadataOnlineSearching: "正在检索开放曲库…",
    .metadataOnlineMatchButton: "自动联网匹配标签与封面",
    .metadataKeepBackingToggle: "标题保留「(伴奏)」后缀",
    .metadataMatchesFound: "已匹配 %d 个结果（点击填入表单，确认后点右上角保存）",
    .metadataNoMatches: "没有找到匹配结果，试试修改检索词。",
    .metadataOnlineHeader: "联网补全",
    .metadataOnlineFooter: "MusicBrainz、Cover Art Archive 与 iTunes 开放曲库，无需账号或 API 密钥。",
    .metadataTagsHeader: "标签",
    .metadataBatchFooter: "仅非空字段会写入全部文件；标题与轨号保持各曲原值。",
    .metadataFileHeader: "文件",
    .metadataFileName: "文件名",
    .metadataFolder: "目录",
    .metadataDuration: "时长",
    .metadataSize: "大小",
    .metadataFileDetailsButton: "媒体文件详情",
    .metadataPlaceholderLocked: "（保持各曲原值）",
    .metadataPlaceholderMixed: "（多项不同 — 未改动则保持原值）",
    .metadataImageReadError: "无法读取所选图片",
    .metadataImageInvalidError: "所选文件不是有效图片",
    .metadataSavedCoverFailedBanner: "标签已保存，但封面下载失败",
    .metadataSavedBanner: "已保存「%@」",
    .metadataCandidateSingle: "单曲",
    .metadataCandidateStaged: "已填入 · 请点上方保存",
    .fileDetailsTitle: "媒体文件详情",
    .fileDetailsSectionFile: "文件",
    .fileDetailsRelativePath: "相对路径",
    .fileDetailsFileSize: "文件大小",
    .fileDetailsModifiedAt: "修改时间",
    .fileDetailsSectionMedia: "媒体",
    .fileDetailsSectionAudio: "音频",
    .fileDetailsLoading: "正在读取…",
    .fileDetailsFormat: "格式",
    .fileDetailsSampleRate: "采样率",
    .fileDetailsBitDepth: "位深",
    .fileDetailsBitrate: "码率",
    .fileDetailsChannels: "声道",
    .fileDetailsResolution: "分辨率",
    .fileDetailsSectionPractice: "练习",
    .fileDetailsBpmUnset: "未检测",
    .fileDetailsMono: "单声道",
    .fileDetailsStereo: "立体声",
    .fileDetailsChannelsCount: "%d 声道",

    // Stem Engine & Model Manager Errors
    .stemModelDownloadFailedFallback: "无法下载 HTDemucs 模型，请检查网络连接后重试",
    .stemModelHttpStatus: "服务器返回 HTTP %d",
    .stemModelInvalidFile: "校验失败：下载的模型文件不完整或格式无效 (%lld KB)",
    .stemModelInstallFailed: "模型安装失败：%@",
    .stemErrModelNotReady: "尚未下载 HTDemucs 6s 分轨模型，请先下载模型 (~105 MB)",
    .stemErrUnreadableAudio: "无法打开音频文件：%@",
    .stemErrDecodingFailed: "无法解码当前音频轨道：%@",
    .stemErrEmptyAudio: "当前音频轨道没有可分离的音频数据",
    .stemErrInferenceFailed: "HTDemucs 分轨推理失败：%@",
    .stemErrWriteFailed: "无法写入分轨缓存：%@",
    .stemErrPcmIncomplete: "PCM 临时文件不完整",
    .stemErrCacheVerifyFailed: "分轨缓存校验失败",
    .stemErrModelLoadFailed: "模型加载失败：%@",
    .stemErrUnsupportedAudioFormat: "不支持的音频格式",
    .stemErrCreateConverterFailed: "无法创建音频转换器",
    .stemErrAllocBufferFailed: "无法分配音频缓冲区",
    .stemErrCreatePcmFailed: "无法创建 PCM 临时文件",
    .stemErrConverterFailed: "音频转换错误",

    // LAN Web Studio (HTML + JS)
    .webTitle: "Play · 局域网管理台",
    .webStatusConnecting: "正在连接…",
    .webTabTracks: "曲目",
    .webTabPlaylists: "播放列表",
    .webTabPractice: "练习",
    .webForgetPinTitle: "清除已记住的 PIN",
    .webDropLead: "将音频或视频文件拖放到此处",
    .webDropOr: "或",
    .webChooseFiles: "选择文件…",
    .webSearchPlaceholder: "搜索标题、歌手、专辑、流派…",
    .webFilterAll: "全部",
    .webFilterAudio: "音频",
    .webFilterVideo: "视频",
    .webColTitle: "标题",
    .webColAlbum: "专辑",
    .webColTime: "时长",
    .webColAdded: "添加日期",
    .webNewPlaylistPlaceholder: "新建播放列表",
    .webPracticePlaylistCheckbox: "练习列表",
    .webSelectPlaylistEmpty: "请选择或创建一个播放列表",
    .webFilterTracksPlaceholder: "筛选曲目…",
    .webLoadInPlayer: "▶ 载入试听播放器",
    .webPresetHeading: "练习预设",
    .webSpeedLabel: "速度",
    .webPitchLabel: "移调",
    .webLoopA: "循环 A 点",
    .webLoopB: "循环 B 点",
    .webSetA: "设为 A 点",
    .webSetB: "设为 B 点",
    .webLoopEnabled: "启用循环",
    .webTargetRepeats: "目标循环次数（0 = 无限）",
    .webSavePreset: "保存预设",
    .webBrowserPreviewNote: "浏览器试听将应用变速与 A/B 循环。",
    .webBookmarksHeading: "段落书签",
    .webBookmarkPlaceholder: "标签（例如：副歌）",
    .webAddAtAb: "按当前 A/B 添加",
    .webAddAtPlayhead: "按播放位置添加",
    .webNothingPlaying: "暂无播放",
    .webPinTitle: "输入管理台 PIN",
    .webPinSubtitle: "在 iPhone 或 iPad 的 Play › 设置 › 局域网网页管理台中查看。",
    .webPinUnlock: "解锁",
    .webPinWrong: "PIN 不正确，请重试",
    .webPinForgotten: "已清除 PIN",
    .webEditMetadataTitle: "编辑标签信息",
    .webFindOnline: "联网查找",
    .webResetToTags: "恢复原始标签",
    .webAddToPlaylistTitle: "添加到播放列表",
    .webStatusFormat: "{platform} · v{version} · {tracks} 首曲目 · {playlists} 个播放列表",
    .webItemsCount: "{n} 项",
    .webNoMatches: "没有匹配结果",
    .webLibraryEmpty: "媒体库为空 — 可将文件拖放到上方上传",
    .webChipEdited: "已编辑",
    .webChipVideo: "视频",
    .webChipPractice: "练习",
    .webChipMissing: "缺失",
    .webChipPreset: "预设",
    .webPreviewTitle: "试听",
    .webUploadQueued: "排队中",
    .webUploadUnsupported: "不支持的格式",
    .webUploadAdded: "已添加",
    .webUploadSaved: "已保存",
    .webUploadErrorPrefix: "错误 ",
    .webUploadNetworkError: "网络错误",
    .webMustBeNumber: "{field} 必须是数字",
    .webSavedToast: "已保存",
    .webResetConfirm: "确定放弃所有修改并恢复为文件内嵌标签吗？",
    .webResetToast: "已恢复原始标签",
    .webSearchingOnline: "正在检索 MusicBrainz / iTunes…",
    .webNoCandidates: "未找到匹配候选项。",
    .webAppliedToast: "已应用",
    .webNoPlaylistsYet: "暂无播放列表 — 请先在「播放列表」页创建。",
    .webAddedToPlaylistToast: "已添加到播放列表",
    .webNoPlaylistsShort: "暂无播放列表",
    .webPlaylistItemsSummary: "{n} 项 · {duration}",
    .webFindTrackPlaceholder: "搜索要添加的曲目…",
    .webMoveUpTitle: "上移",
    .webMoveDownTitle: "下移",
    .webCopyPresetTitle: "复制曲目预设到此项",
    .webClearPresetTitle: "清除此项预设",
    .webEmptyPlaylist: "播放列表为空",
    .webDeletePlaylistConfirm: "确定删除播放列表「{name}」吗？",
    .webNoSavedPresetToast: "该曲目暂无已保存的练习预设",
    .webPresetCopiedToast: "已复制预设",
    .webChooseTrackPlaceholder: "— 选择曲目 —",
    .webLoopMarkerFormatError: "循环时间格式应为 分:秒.毫秒（例如 1:23.450）",
    .webChooseTrackFirstError: "请先选择曲目",
    .webLoadTrackFirstError: "请先在播放器中载入此曲目",
    .webPresetSavedToast: "练习预设已保存",
    .webPresetClearedToast: "练习预设已重置为默认",
    .webPresetResetToast: "已重置预设",
    .webJumpTitle: "跳转",
    .webUseAsLoopTitle: "设为 A-B 循环",
    .webNoBookmarksYet: "暂无段落书签",
    .webDefaultCueLabel: "段落",
    .webSetLoopAFirstError: "请先设置循环 A 点",
    .webOfflineStatus: "连接已断开 — 请确认 Play 处于前台并已开启网页管理台",
    .webMissingTrack: "曲目缺失",
    .webErrLoopOrder: "B 点必须在 A 点之后",
    .webErrLoopTooShort: "循环区间至少需要 200 毫秒",
    .webErrLoopNeedsAB: "启用循环需要同时设置 A 点和 B 点",
    .webErrUnsupportedFileType: "不支持的文件类型 .%@",
    .webErrTooManyFiles: "同名文件过多：%@",
    .webErrMetadataLookupUnavailable: "联网元数据检索当前不可用",

    // Guitar Tone Studio (NAM + IR + TONE3000)
    .toneHeaderTitle: "音色",
    .toneLiveOn: "监听中",
    .toneLiveOff: "静音",
    .toneNoInterfaceShort: "未接声卡",
    .toneFeedbackGuardTitle: "防啸叫安全静音",
    .toneFeedbackGuardMessage: "未检测到 USB 声卡或有线耳机。请插上 Audient / RØDE 等声卡，或直接点击下方「干声循环试音」体验音色。",
    .toneMicPermissionDenied: "未授予音频输入权限，请在系统设置中允许 Play 访问麦克风/声卡输入。",
    .toneTunerTitle: "调音表",
    .toneTunerMute: "静音调音",
    .toneTunerInTune: "音准",
    .toneTunerWaiting: "请拨响琴弦…",
    .tonePresetUnsaved: "参数已修改（未保存）",
    .tonePresetSavedHint: "已保存 · 练习模式可直接选用",
    .tonePresetSaveAs: "另存为新预设",
    .tonePresetSaveAsPlaceholder: "例如：孤独摇滚副歌 Lead",
    .tonePresetRevert: "还原未保存修改",
    .tonePresetRevertShort: "恢复",
    .tonePresetRevertedBanner: "已恢复预设「%@」",
    .tonePresetResetFactory: "恢复出厂预设参数",
    .tonePresetDeleteConfirmTitle: "删除预设「%@」？",
    .tonePresetDeleteConfirmMsg: "将永久删除该自定义音色预设，不影响已下载的 NAM / IR 模型文件。",
    .tonePresetSavedBanner: "已保存预设「%@」",
    .tonePresetPickerTitle: "选择音色预设",
    .tonePresetTabBuiltIn: "预置",
    .tonePresetTabCustom: "自定义",
    .tonePresetBuiltInBadge: "预置",
    .tonePresetCustomBadge: "自定义",
    .tonePresetBuiltInReadOnlyHint: "预置只读 · 调参后点「另存为」保存到自定义",
    .tonePresetBuiltInUnsaved: "预置已微调 · 请另存为自定义",
    .tonePresetSaveAsShort: "另存为",
    .tonePresetPickerBuiltInNotice: "预置音色受保护不可修改或删除；点击右侧复制图标可另存为自定义。",
    .tonePresetCustomEmptyTitle: "暂无自定义预设",
    .tonePresetCustomEmptyHint: "微调任意预置音色后点击「另存为」，或导入 .playtone 文件即可保存在这里。",
    .tonePresetSaveCurrentAsCustom: "将当前音色另存为自定义",
    .tonePresetActiveBadge: "使用中",
    .toneBlockGate: "门限",
    .toneBlockDrive: "推子",
    .toneBlockNam: "NAM",
    .toneBlockCab: "IR 箱体",
    .toneBlockEq: "EQ",
    .toneBlockSpace: "空间",
    .toneGateTitle: "输入与噪声门 Gate",
    .toneGateThreshold: "门限阈值",
    .toneGateRelease: "释放时间",
    .toneCalibrateLink: "声卡通道与 dBu 校准",
    .toneDriveTitle: "前级推子（内置电路 / 单块 NAM）",
    .toneDriveModeTS808: "TS808",
    .toneDriveModeBD2: "BD-2",
    .toneDriveModeRAT: "RAT",
    .toneDriveModeCleanBoost: "激励",
    .toneDriveModePedalNam: "单块 NAM",
    .toneDriveAmount: "激励度",
    .toneDriveTone: "音色明暗",
    .toneDriveLevel: "输出电平",
    .tonePedalNamInput: "单块输入推力",
    .tonePedalNamMix: "单块干湿比 (Mix)",
    .tonePedalNamTone: "单块明暗 (Tone)",
    .toneGearStagesHeader: "同装备通道 / 增益档位",
    .toneFamilyStageCount: "%d 档",
    .tonePickBuiltInPedal: "内置 / 本地单块",
    .toneNamTitle: "NAM 神经网络箱头",
    .tonePickBuiltInAmp: "内置经典 / 本地箱头",
    .toneOpenTone3000: "TONE3000 选音色",
    .toneImportLocalFile: "导入本地文件",
    .toneInputTrim: "箱头输入微调",
    .toneOutputLevel: "箱头输出电平",
    .toneSlimQuality: "A2 精度档位",
    .toneCabTitle: "零延迟 IR 箱体模拟",
    .toneCabFullRigHint: "当前模型为 Full Rig（已含箱体），建议关闭 IR 避免重复叠加。",
    .tonePickBuiltInIr: "内置经典 / 本地 IR",
    .toneCabHpf: "高通切除 (HPF)",
    .toneCabLpf: "低通平滑 (LPF)",
    .toneCabSteepLpf: "48 dB/oct 陡峭低通",
    .toneCabLevel: "箱体电平",
    .toneEqTitle: "4 段均衡与后置压缩",
    .toneEqBass: "低频",
    .toneEqMid: "中频",
    .toneEqTreble: "高频",
    .toneEqPresence: "临场度",
    .toneCompEnable: "后置光学压缩（增加延音）",
    .toneCompThreshold: "压缩阈值",
    .toneCompRatio: "压缩比",
    .toneSpaceTitle: "立体声延迟与混响",
    .toneDelayEnable: "立体声延迟",
    .toneDelayPingPong: "乒乓",
    .toneDelaySyncBpm: "同步曲目 BPM",
    .toneDelayTime: "延迟时间",
    .toneDelayFeedback: "反馈",
    .toneDelayTone: "回声低通",
    .toneDelayMix: "延迟干湿比",
    .toneReverbEnable: "板式混响",
    .toneReverbDecay: "混响时间",
    .toneReverbDamping: "高频阻尼",
    .toneReverbMix: "混响干湿比",
    .toneAuditionTitle: "干声循环试音（双手脱琴调参）",
    .toneAuditionSubtitle: "用内置或自录的干声循环播放，随时切换箱头 / IR 对比听感",
    .toneAuditionStop: "停止试音",
    .toneAuditionJRock: "日摇节奏",
    .toneAuditionLead: "主音 Solo",
    .toneAuditionBlues: "布鲁斯",
    .toneAuditionClean: "清音分解",
    .toneAuditionRecord: "录干声",
    .toneAuditionStopRec: "停录",
    .toneAuditionPlayRec: "播自录",
    .toneIoSheetTitle: "声卡 I/O 与电平校准",
    .toneIoRouteHeader: "当前音频路由",
    .toneIoInterfacePresets: "声卡一键校准（Audient / RØDE 等）",
    .toneIoChannelHeader: "乐器输入通道",
    .toneIoBufferHeader: "硬件缓冲区（越小延迟越低）",
    .toneIoDbuHeader: "声卡 0 dBFS 满幅标定",
    .toneIoCalibrateNamToggle: "自动对齐 .nam 内置 input_level_dbu",
    .toneIoSpeakerOverride: "允许通过手机扬声器监听（注意防啸叫）",
    .toneAssetPickerAmpTitle: "选择 NAM 箱头",
    .toneAssetPickerPedalTitle: "选择单块推子 NAM",
    .toneAssetPickerIrTitle: "选择箱体 IR (.wav)",
    .toneAssetSectionBuiltIn: "内置精选经典库（含介绍）",
    .toneAssetSectionCustom: "TONE3000 缓存与本地导入",
    .tone3000Title: "TONE3000 音色库",
    .tone3000Connected: "已通过 OAuth 2.0 PKCE 连接",
    .tone3000SetupTitle: "连接你的 TONE3000 账号",
    .tone3000SetupSubtitle:
      "前往 tone3000.com › Settings › API Keys 生成 Publishable Key (t3k_pub_...)，并添加回调地址 miniplayer://oauth/tone3000。密钥仅保存在本机 Keychain。",
    .tone3000KeyPlaceholder: "粘贴 t3k_pub_... Publishable Key",
    .tone3000CopyRedirect: "复制回调地址",
    .tone3000SignIn: "OAuth 登录 TONE3000",
    .tone3000SignOut: "退出登录",
    .tone3000WebPicker: "网页选音",
    .tone3000SearchPlaceholder: "搜索箱头 / 单块 / IR（如 JCM800, Twin, V30）",
    .tone3000FeedTrending: "热门",
    .tone3000FeedLatest: "最新",
    .tone3000FeedFavorites: "收藏",
    .tone3000FeedDownloaded: "已下载",
    .tone3000LoadVariant: "加载",
    .tone3000Downloading: "正在下载模型…",
    .tone3000QuickSearchHeader: "孤独摇滚 / John Mayer 热门搜包",
    .tone3000DownloadPack: "一键下全套 (%d 档)",
    .tone3000DownloadingPackProgress: "正在下载 %d/%d…",
    .tone3000PackLoadedBanner: "已打包导入「%@」(%d 档)",
    .tonePracticeGuitarOn: "吉他监听",
    .tonePracticeGuitarOff: "吉他静音",
    .tonePracticePanelTitle: "吉他音色预设",
    .tonePracticeOpenStudio: "去音色台精调",
    .tonePracticeGuitarLevel: "实时吉他音量",
    .tonePracticeBackingLevel: "伴奏音轨音量",
    .tonePracticeBindTrack: "记住此曲默认使用当前音色",
    .tonePracticeBoundBanner: "已将「%@」设为当前曲目的默认音色",
    .tonePracticeUnboundBanner: "已取消此曲的默认音色绑定",
    .tonePresetExportCurrent: "导出当前预设 (.playtone.json)",
    .tonePresetExportAll: "导出全部预设 (.playtone.json)",
    .tonePresetImportFile: "导入预设 / 编排文件",
    .tonePresetImportedBanner: "已导入 %d 个音色预设",
    .toneArrangementTitle: "歌曲分段编排",
    .toneArrangementAutoSwitch: "自动切音色",
    .toneArrangementAddSection: "添加当前分段",
    .toneArrangementSectionPlaceholder: "例如：S1 前奏 / S2 主音 / 副歌",
    .toneArrangementEmptyHint: "在任意播放位置添加分割符把曲目分为多段，可按段循环并自动 20ms 无缝切换音色",
    .toneArrangementExport: "导出编排",
    .toneArrangementImport: "导入编排",
    .toneArrangementImportedBanner: "已导入 %d 份歌曲分段编排",
    .toneArrangementAddedBanner: "已添加分段「%@」→ %@",
    .toneArrangementDeleteSection: "删除分段",
    .toneRouteWiredShort: "有线",
    .toneFilterAll: "全部",
    .toneFilterAmp: "箱头",
    .toneFilterFullRig: "一体箱",
    .toneFilterPedal: "单块",
    .toneFilterIR: "箱体 IR",
    .toneErrFileTooLarge: "文件超过 64 MB 安全限制",
    .toneErrUnsupportedToneFile: "不支持的音色文件（仅支持 .nam 或 .wav）",
    .toneErrUnsupportedSchema: "不支持的预设或编排文件格式",
  ]

  // MARK: - English (`en`)

  public static let en: [L10nKey: String] = [
    // Common
    .cancel: "Cancel",
    .save: "Save",
    .done: "Done",
    .ok: "OK",
    .close: "Close",
    .create: "Create",
    .add: "Add",
    .remove: "Remove",
    .delete: "Delete",
    .rename: "Rename",
    .reset: "Reset",
    .retry: "Retry",
    .apply: "Apply",
    .play: "Play",
    .pause: "Pause",
    .unknown: "Unknown",
    .more: "More",

    // Language settings
    .settingsLanguageSection: "Language",
    .settingsLanguageTitle: "App Language",
    .settingsLanguageFooter:
      "Applies immediately without restarting and syncs with the LAN Web Studio.",
    .languageSystem: "System Default",

    // Root tabs & notices
    .tabLibrary: "Library",
    .tabPlaylists: "Playlists",
    .tabTone: "Amp",
    .playbackNoticeTitle: "Playback Notice",

    // Library tabs & headers
    .libraryTabFolders: "Folders",
    .libraryTabAlbums: "Albums",
    .libraryTabArtists: "Artists",
    .libraryTabVideos: "Videos",
    .librarySettingsAccessibility: "Settings",
    .libraryScanning: "Scanning…",
    .libraryBatchProgress: "Auto-matching %d/%d",
    .libraryRootFoldersHeader: "Added Folders (%d) · Tree View",
    .libraryFlatFoldersHeader: "Flat View · %d Folders",
    .libraryRootBreadcrumb: "Roots",
    .libraryEmptyFoldersTitle: "Only Scans Folders You Choose",
    .libraryEmptyFoldersMessage:
      "Tap the button at bottom right to add folders from Files, iCloud Drive, or USB storage, or upload from your computer via Settings › LAN Web Studio.",
    .libraryEmptyFlatTitle: "No Files Yet",
    .libraryEmptyFlatMessage: "Tap the button at bottom right to add a local folder.",
    .libraryEmptyFolderSingle: "This Folder Is Empty",
    .libraryEmptyVideosTitle: "No Videos Yet",
    .libraryEmptyFilesTitle: "No Files Yet",
    .libraryEmptyTracksMessage:
      "Add local folders in Folders, or upload from your computer in Settings › LAN Web Studio. Files in practice or ungrouped folders are hidden here.",
    .libraryEmptyAlbumsTitle: "No Albums Yet",
    .libraryEmptyAlbumsMessage:
      "Albums are grouped automatically from tags. Files in practice or ungrouped folders are excluded.",
    .libraryEmptyArtistsTitle: "No Artists Yet",
    .libraryEmptyArtistsMessage:
      "Artists are grouped automatically from tags. Files in practice or ungrouped folders are excluded.",
    .libraryAddFolderAccessibility: "Add Folder",
    .libraryFolderMenuAccessibility: "Folder Menu",
    .libraryCurrentFolderMenuAccessibility: "Current Folder Menu",
    .librarySubfolderMenuAccessibility: "Subfolder Menu",
    .libraryBackParentAccessibility: "Back to Parent Folder",
    .libraryToggleTreeToFlatAccessibility: "Tree view active; tap to switch to flat view",
    .libraryToggleFlatToTreeAccessibility: "Flat view active; tap to switch to tree view",
    .libraryDocumentsRootName: "On My iPhone · Play",

    // Sort orders & unknown metadata fallbacks
    .sortTitle: "Title",
    .sortArtist: "Artist",
    .sortAlbum: "Album",
    .sortRecentlyAdded: "Recently Added",
    .sortDuration: "Duration",
    .sortBpm: "BPM",
    .unknownAlbum: "Unknown Album",
    .unknownArtist: "Unknown Artist",
    .untitledPlaylist: "Untitled",

    // Badges & folder rules
    .badgePractice: "Practice",
    .badgePracticeFolder: "Practice Folder",
    .badgeExcludedFromGrouping: "Ungrouped",
    .badgeOffline: "Offline",
    .folderBannerPractice:
      "Practice Folder: playing any track or video here opens the Practice workbench automatically",
    .folderBannerExcluded:
      "Excluded from Auto-Grouping: files here are hidden from Albums, Artists, and Videos",
    .folderActionSetPractice: "Set as Practice Folder",
    .folderActionUnsetPractice: "Unset Practice Folder",
    .folderActionPracticeInheritedSubtitle: "Inherited from a parent practice folder",
    .folderActionPracticeSubtitle:
      "Playing tracks in this folder opens the Practice workbench automatically",
    .folderActionSetExclude: "Exclude from Auto-Grouping",
    .folderActionUnsetExclude: "Include in Auto-Grouping",
    .folderActionExcludeSubtitle: "Hide from Albums, Artists, and Videos tabs",
    .folderActionAddAllToPlaylist: "Add All to Playlist",
    .folderActionAddAllSubtitle: "Add %d media items to a playlist",
    .folderActionEmptySubtitle: "Folder is empty",
    .folderActionCancelBatch: "Cancel Auto-Match (%d/%d)",
    .folderActionBatchAutoMatch: "Batch Auto-Match Tags & Cover",
    .folderActionBatchAutoMatchSubtitle: "Keyless lookup via MusicBrainz / iTunes",
    .folderActionBatchEdit: "Batch Edit Tags",
    .folderActionRescanRoot: "Incremental Rescan",
    .folderActionRemoveRoot: "Remove Root Folder",
    .folderActionRemoveRootSubtitle: "Removes index only; never deletes files on disk",
    .folderRemoveConfirmTitle: "Remove “%@”?",
    .folderRemoveConfirmMessage:
      "This only removes the folder from Play's index and never deletes any physical files.",
    .folderRemoveConfirmButton: "Remove Index",
    .folderRemovedBanner: "Removed “%@”",
    .swipePractice: "Practice",
    .swipeUnsetPractice: "Unset",
    .swipeRemove: "Remove",
    .swipeRescan: "Scan",
    .swipeTags: "Tags",
    .swipeRename: "Rename",
    .swipeDelete: "Delete",

    // Counts & metadata displays
    .mediaCount: "%d items",
    .subfolderStatsWithSubs: "%d items · %d subfolders",
    .subfolderStatsOnlyMedia: "%d items",
    .tracksCountShort: "%d tracks",
    .filesCountShort: "%d files",
    .albumTracksSummary: "%d tracks · %@",
    .artistAlbumsTracksSummary: "%d albums · %d tracks",
    .artistAlbumsHeader: "Albums",
    .artistSongsHeader: "Tracks (%d)",
    .albumMenuAccessibility: "Album Menu",
    .albumPlayAll: "Play All",
    .albumPracticePlay: "Practice",
    .albumAutoIdentifyTitle: "Auto-Identify All Tracks Online",
    .albumAutoIdentifySubtitle:
      "Keyless lookup via MusicBrainz / iTunes / LRCLIB for titles, albums, and HD artwork",
    .albumCancelBatch: "Cancel Batch Match",
    .albumBatchAutoMatch: "Batch Auto-Match Online",
    .albumBatchEdit: "Batch Edit Album Tags",
    .addAllToPlaylistTitle: "Add to Playlist",
    .addToPlaylistSelectedCount: "%d media files selected",
    .addToPlaylistMenuLabel: "Add to Playlist / Practice List",
    .newPlaylistAction: "New Playlist",
    .newPlaylistEllipsis: "New Playlist…",
    .newPracticePlaylistAction: "New Practice Playlist",
    .newPracticePlaylistEllipsis: "New Practice Playlist…",
    .practicePlaylistPrefix: "Practice · %@",
    .trackMenuEditTags: "Edit Tags",
    .trackMenuDetectBpm: "Detect BPM",

    // Playlists
    .playlistTabAll: "All",
    .playlistTabPractice: "Practice",
    .playlistTabBookmarks: "With Cues",
    .playlistExportM3u8: "Export .m3u8",
    .playlistFabAccessibility: "New Playlist or Practice Playlist",
    .playlistMenuAccessibility: "Playlist Menu",
    .playlistItemMenuAccessibility: "Track Menu",
    .playlistNewTitle: "New Playlist",
    .playlistNewSubtitle:
      "Create a standard playlist or a practice list that remembers speed, pitch, and A-B cues",
    .playlistNewWithFilesSubtitle: "Adding %d files",
    .playlistNewWithFilesPracticeSubtitle:
      "Adding %d files; opens Practice Mode automatically on playback",
    .playlistNewPlaceholder: "e.g., Band Rehearsal Setlist",
    .playlistTogglePracticeTitle: "Practice Playlist",
    .playlistTogglePracticeSubtitle: "Automatically open the Practice workbench on playback",
    .playlistCreatedBanner: "Created “%@”",
    .playlistRenameTitle: "Rename Playlist",
    .playlistRenameSubtitle: "Update the playlist display name",
    .playlistRenamePlaceholder: "Playlist name",
    .playlistRenamedBanner: "Renamed to “%@”",
    .playlistDeleteTitle: "Delete “%@”?",
    .playlistDeleteMessage: "Deletes the playlist only. Your media files will not be affected.",
    .playlistDeleteSubtitle: "Removes playlist only; keeps media files",
    .playlistDeleteButton: "Delete Playlist",
    .playlistDeletedBanner: "Deleted “%@”",
    .playlistSwitchToNormal: "Switch to Standard Playlist",
    .playlistSetAsPractice: "Set as Practice Playlist",
    .playlistSwitchPracticeSubtitle:
      "Opens the Practice workbench when playing tracks in this list",
    .playlistEmptyPracticeTitle: "No Practice Playlists",
    .playlistEmptyAllTitle: "No Playlists Yet",
    .playlistEmptyMessage:
      "Practice playlists remember speed, pitch, and A-B loops per track and open the Practice workbench automatically. Tap + to create one.",
    .playlistItemsCount: "%d items",
    .playlistItemsWithBookmarks: "%d items · %d cues",
    .playlistItemsNormalSuffix: "%d items · Standard Playlist",
    .playlistItemsPracticeSuffix: "%d items · Practice Playlist",
    .playlistChipSemitones: "%+.0f st",
    .playlistChipAbPreset: "A-B Preset",
    .playlistBookmarksEmptyTitle: "No Section Cues Yet",
    .playlistBookmarksEmptyMessage:
      "No saved A-B cues yet. Open Practice Mode in Now Playing, set A/B markers, and save a cue for 1-tap recall here.",
    .playlistTrackCuesCount: "%@ · %d cues",
    .playlistDeletedEmptyTitle: "Playlist Deleted",
    .playlistDetailPracticeModeTitle: "Practice Playlist Mode",
    .playlistDetailPracticeModeSubtitle:
      "Automatically open the Practice workbench for audio or video in this list",
    .playlistDetailAddTracks: "Add Tracks",
    .playlistDetailEmptyTitle: "No Tracks in Playlist",
    .playlistDetailEmptyMessage:
      "Tap Add Tracks above to pick audio or lesson videos from your library.",
    .playlistDetailRemovedTrackBanner: "Removed “%@” from playlist",
    .playlistDetailMissingFile: "Missing file (folder offline)",
    .playlistDetailAddTracksMenu: "Add Tracks / Videos",
    .playlistDetailMoveUp: "Move Up",
    .playlistDetailMoveDown: "Move Down",
    .playlistDetailResetPreset: "Reset Practice Preset",
    .playlistDetailRemoveFromList: "Remove from Playlist",
    .trackPickerPlaceholder: "Filter tracks or videos…",
    .trackPickerTitle: "Add Audio or Video",
    .trackPickerAddCount: "Add (%d)",

    // AppModel banners & diagnostics
    .bannerOfflineRoots: "Offline: %@",
    .bannerAddedFolder: "Added “%@”",
    .bannerAddFolderFailed: "Could not add folder: %@",
    .bannerRescannedRoot: "Rescanned “%@”: %d updated",
    .bannerFolderPracticeOn: "Set as Practice Folder",
    .bannerFolderPracticeOff: "Removed Practice Folder rule",
    .bannerFolderExcludeOn: "Excluded from Auto-Grouping",
    .bannerFolderExcludeOff: "Included in Auto-Grouping",
    .bannerBpmNotDetected: "No steady beat detected for “%@”. Try Tap tempo manually.",
    .bannerCandidateApplied: "Updated “%@”",
    .bannerBatchUpdatedTags: "Updated tags for %d files",
    .bannerBatchMatchDone: "Batch match complete: %d/%d matched",
    .bannerCachesCleared: "Local caches cleared",
    .bannerAddedToPlaylist: "Added to “%@”",
    .bannerAddedTracksToPlaylist: "Added %d files to “%@”",
    .bannerBookmarkSaved: "Saved cue “%@”",
    .bannerBookmarkUpdated: "Updated “%@” with current A-B",
    .diagnosticsHeader: "Diagnostics (Play iOS)",
    .diagnosticsAppLine: "App: Play iOS %@ (%@)",
    .diagnosticsDeviceLine: "Device: %@ iOS %@",
    .diagnosticsLibraryLine: "Library: %d files, %d roots, %d playlists, %d folder rules",
    .diagnosticsNowPlayingLine: "Now playing: %@ [%@]",
    .diagnosticsPracticeLine: "Practice: %@, speed=%.2fx, pitch=%+.2f, loop=%@",
    .diagnosticsStemsLine: "Stems: %@, unityMix=%@",
    .diagnosticsOn: "on",
    .diagnosticsOff: "off",
    .diagnosticsReady: "ready",
    .diagnosticsNone: "none",

    // Repeat modes & playback
    .repeatAll: "Repeat All",
    .repeatOne: "Repeat One",
    .repeatOff: "Repeat Off",
    .playbackPracticeLooping: "A-B Loop",
    .playbackStemMixActive: "Stem Mix",
    .playbackStemDownloadFailed: "Model download failed: %@",
    .playbackStemCacheCorrupt: "Stem cache is corrupted; please retry",
    .practiceVideoAudioUnavailable:
      "This video has no audio track that can be processed, so stems and pitch shift are unavailable",
    .playbackTrackUnavailable: "“%@” is unavailable (folder offline?)",
    .playbackCustomVideoDecodeFailed: "Cannot decode “%@” (%@ video)",
    .playbackVideoPlayFailed: "Cannot play “%@”: %@",
    .playbackUnsupportedVideoFormat: "Unsupported video format",
    .miniPlayerNextAccessibility: "Next Track",

    // Now Playing & Lyrics & Queue & Sleep Timer
    .nowPlayingTitle: "Now Playing",
    .nowPlayingPracticeExitPill: "Practice Mode · Tap to Exit",
    .nowPlayingEmptyTitle: "Nothing Playing",
    .nowPlayingEmptyMessage: "Choose a track or video from your library.",
    .nowPlayingCollapseAccessibility: "Collapse",
    .nowPlayingFullscreenAccessibility: "Fullscreen",
    .nowPlayingSleepTimer: "Sleep Timer",
    .nowPlayingQueueTitle: "Playing Queue",
    .nowPlayingVideoSeekMode: "Video Loop Seeking",
    .nowPlayingVideoSeekAuto: "Auto Fast",
    .nowPlayingVideoSeekPrecise: "Exact Frame",
    .nowPlayingFileDetails: "File Details",
    .nowPlayingShowLyricsAccessibility: "Show Lyrics",
    .nowPlayingHideLyricsAccessibility: "Hide Lyrics",
    .nowPlayingLyricsPill: "Lyrics",
    .nowPlayingShuffleOnAccessibility: "Shuffle: On",
    .nowPlayingShuffleOffAccessibility: "Shuffle: Off",
    .nowPlayingPreviousAccessibility: "Previous Track",
    .nowPlayingEnterPracticeAccessibility: "Enter Practice Mode",
    .nowPlayingCountInActive: "Counting In",
    .nowPlayingCountInBadge: "4-Beat Count-In",
    .nowPlayingRestartFromAAccessibility: "Restart from A (double-tap for start)",
    .nowPlayingRewind5sAccessibility: "Rewind 5 seconds",
    .nowPlayingForward5sAccessibility: "Forward 5 seconds",
    .nowPlayingProgressAccessibility: "Playback Progress",
    .videoZoomReset: "%.1fx · Reset",
    .videoMirrorBadge: "Mirrored",
    .videoSurfaceAccessibility: "Video surface; pinch to zoom, tap to play or pause",
    .videoExitFullscreenAccessibility: "Exit Fullscreen",
    .lyricsEmpty: "No Lyrics",
    .lyricsFetchButton: "Fetch Synced Lyrics from LRCLIB",
    .lyricsNotFound: "No lyrics found on LRCLIB for this track",
    .lyricsFetchFailed: "Fetch failed: %@",
    .sleepRemainingNotice: "Pausing in about %d min",
    .sleepAfterTrackNotice: "Pausing after current track",
    .sleepMinutesOption: "%d min",
    .sleepAfterCurrentTrack: "Stop After Current Track",
    .sleepTurnOff: "Turn Off Sleep Timer",

    // Practice Deck
    .practiceBarsInteger: "%d bars",
    .practiceBarsSingular: "1 bar",
    .practiceBarsDecimal: "%.1f bars",
    .practiceLoopNone: "No A-B Loop",
    .practiceLoopWaitingB: "A %@ · Set B",
    .practiceLoopPassCount: " · Pass %d",
    .practiceLoopSuspended: " · Paused",
    .practiceLoopModeOff: "Off",
    .practiceLoopModeTrack: "Track",
    .practiceLoopModeSection: "Section",
    .practiceLoopModeOffFull: "No Loop",
    .practiceLoopModeTrackFull: "Loop Track",
    .practiceLoopModeSectionFull: "Loop Current Section",
    .practiceLoopSectionShort: "Section Loop",
    .practiceLoopTrackShort: "Track Loop",
    .practiceSplitSectionShort: "Split",
    .practiceSplitSectionHere: "Split Section Here",
    .practiceSplitDisabledHint: "Cannot add a divider at the start, end, or on an existing split",
    .practiceSplitAddedBanner: "Added divider at %@ (%@)",
    .practiceSectionRenameAction: "Rename Section",
    .practiceSectionRenamePlaceholder: "e.g. Intro / Verse / Chorus / Solo",
    .practiceSectionPickToneAction: "Choose Section Tone",
    .practiceSectionMergeDeleteAction: "Merge & Delete Section",
    .practiceRestartSectionAccessibility: "Restart current section (double tap for 0:00)",
    .practiceWaveformAccessibility: "Waveform Progress",
    .practiceDragMarkerAccessibility: "Drag %@ Marker",
    .practiceBookmarksChip: "Cues",
    .practiceSaveBookmarkTitle: "Save Section Cue",
    .practiceSaveBookmarkSubtitle: "Tap a preset to save instantly",
    .practiceBookmarkCustomPlaceholder: "Custom label",
    .practiceBookmarkRangeLoop: "Save A-B Loop: %@ – %@",
    .practiceBookmarkRangePosition: "Save Position: %@",
    .practiceBookmarkUpdateRange: "Update with Current A-B",
    .practiceBookmarkRenameTitle: "Rename Section Cue",
    .practiceBookmarkRenamePlaceholder: "Cue name",
    .practiceBookmarkRenameAction: "Rename Cue",
    .practiceBookmarkDeleteAction: "Delete Cue",
    .bookmarkPresetIntro: "Intro",
    .bookmarkPresetVerse: "Verse",
    .bookmarkPresetPreChorus: "Pre-Chorus",
    .bookmarkPresetChorus: "Chorus",
    .bookmarkPresetBridge: "Bridge",
    .bookmarkPresetSolo1: "Solo 1",
    .bookmarkPresetSolo2: "Solo 2",
    .bookmarkPresetOutro: "Outro",
    .practicePauseLoopAccessibility: "Pause Loop",
    .practiceResumeLoopAccessibility: "Resume Loop",
    .practiceClearAbAccessibility: "Clear A-B Loop",
    .practiceSetMarkerAccessibility: "Set Marker %@",
    .practicePitchAccessibility: "Pitch Shift",
    .practiceStemsAccessibility: "AI 5-Stem Separation",
    .practiceCountInShort: "4b",
    .practiceCountInAccessibility: "4-Beat Count-In",
    .practiceKeepScreenOnAccessibility: "Keep Screen On",
    .practiceVideoMirrorAccessibility: "Mirror Video",
    .practiceSpeedDownAccessibility: "Slower 5%",
    .practiceSpeedResetAccessibility: "Speed %.2fx; tap to reset to 1.00x",
    .practiceSpeedUpAccessibility: "Faster 5%",
    .practiceBpmAccessibility: "BPM %@",
    .practicePitchTitle: "Pitch Shift (Speed Preserved)",
    .practicePitchReadout: "%+d st %+d ct",
    .practicePitchDown1: "-1 st",
    .practicePitchUp1: "+1 st",
    .practicePitchOriginal: "Original (0 st)",
    .practicePitchResetOriginal: "Reset Pitch",
    .practiceStemsTitle: "HTDemucs 5-Stem Separation",
    .practiceStemsDownloading: "Downloading HTDemucs 6s model… %d%%",
    .practiceStemsCheckingModel: "Checking model…",
    .practiceStemsDecodingAudio: "Decoding audio…",
    .practiceStemsRunningInference: "Separating stems (segment %d/%d)…",
    .practiceStemsRetry: "Retry AI Separation",
    .practiceStemsNeedModelTitle: "Download Meta HTDemucs 6s offline model (~105 MB)",
    .practiceStemsNeedModelBody:
      "Download once and run all stem separation offline on device. Mix Vocals, Guitar, Bass, Drums, and Other independently.",
    .practiceStemsDownloadAndSeparate: "Download & Separate",
    .practiceStemsDownloadOnly: "Download Only",
    .practiceStemsModelReadyTitle: "HTDemucs 6s Model Ready",
    .practiceStemsModelReadyBody:
      "Separate this track into Vocals, Guitar, Bass, Drums, and Other stems. Results are cached locally for instant reuse.",
    .practiceStemsStart: "Start 5-Stem Separation",
    .stemVocals: "Vocals",
    .stemGuitar: "Guitar",
    .stemBass: "Bass",
    .stemDrums: "Drums",
    .stemOther: "Other",
    .stemMuteAccessibility: "Mute %@",
    .stemUnmuteAccessibility: "Unmute %@",
    .stemSoloAccessibility: "Solo %@",
    .stemUnsoloAccessibility: "Unsolo %@",
    .practiceBpmUnknownHeader: "BPM Unknown · Tap or Auto",
    .practiceBpmDownbeatSuffix: " · Beat 1 %@",
    .practiceBpmMinus1Accessibility: "BPM -1",
    .practiceBpmPlus1Accessibility: "BPM +1",
    .practiceBpmTap: "Tap",
    .practiceBpmTapValue: "Tap %.0f",
    .practiceBpmAuto: "Auto",
    .practiceBpmBarSnap: "Bar Snap",
    .practiceBpmAlignDownbeat: "Align Beat 1",
    .practiceBpmAlignHint: "Tap on beat 1 to align waveform bar ticks",
    .practiceDownbeatLabel: "Beat 1:",
    .practiceDownbeatMinus1Beat: "-1b",
    .practiceDownbeatPlus1Beat: "+1b",
    .practiceDownbeatHalfBar: "±2b",

    // Settings, LAN Studio, Feedback, Metadata Editor & File Details
    .settingsTitle: "Settings",
    .settingsLibrarySection: "Library & Wireless",
    .settingsWebStudioTitle: "LAN Web Studio",
    .settingsWebStudioSubtitle: "Upload tracks, edit tags & practice cues over Wi-Fi",
    .settingsRunningBadge: "Running",
    .settingsRescanOnLaunch: "Incremental Rescan on Launch",
    .settingsAutoDetectBpm: "Auto-Detect BPM in Background",
    .settingsLibraryFooter: "Add or remove library folders from the Folders tab.",
    .settingsCacheSection: "Local Cache",
    .settingsCacheTitle: "Clear Artwork, Waveform & Stem Caches",
    .settingsCacheUsed: "Using %@",
    .settingsCacheCalculating: "Calculating…",
    .settingsCacheClearButton: "Clear",
    .settingsCacheConfirmTitle: "Clear Local Caches?",
    .settingsCacheConfirmMessage:
      "Your media files will not be deleted. Artwork, waveforms, and stems will be regenerated as needed.",
    .settingsCacheConfirmPreviewTitle: "Artwork, Waveform & Stem Caches",
    .settingsCacheConfirmSize: "Currently using %@",
    .settingsCacheConfirmButton: "Clear Caches",
    .settingsAboutSection: "About & Feedback",
    .settingsVersion: "Version",
    .settingsExportDiagnostics: "Export Diagnostic Log",
    .settingsExportDiagnosticsSubtitle: "Last 10 min of audio, guitar rig & stutter telemetry",
    .settingsSendFeedback: "Send Feedback to Agent",
    .studioEnableTitle: "Enable Web Studio",
    .studioRunningStatus: "LAN Server Running",
    .studioStoppedStatus: "Stopped",
    .studioOpenInBrowser: "Open in Computer Browser",
    .studioCopyLink: "Copy Link",
    .studioLinkCopiedBanner: "Link copied",
    .studioHelpFooter:
      "Computers on the same Wi-Fi can upload files, preview audio, and edit tags or practice cues. Keep Play in the foreground during transfers.",
    .studioSecuritySection: "Security & Port",
    .studioPinPlaceholder: "Access PIN (optional)",
    .studioSavePin: "Save PIN",
    .studioPinClearedBanner: "PIN disabled",
    .studioPinSavedBanner: "PIN saved",
    .studioPortLabel: "Port",
    .studioApplyPort: "Apply Port",
    .studioPortRangeError: "Port must be between 1024 and 65535",
    .studioActivityLog: "Activity Log",
    .studioStartError: "Could not start Web Studio on port %d: %@",
    .studioStoppedError: "Web Studio stopped: %@",
    .feedbackDefaultSummary: "App Feedback",
    .feedbackAttachmentSummary: "Screenshot Feedback",
    .feedbackEmailHeader: "Agent Feedback Email",
    .feedbackEmailInvalid: "Invalid email address",
    .feedbackEmailFooter: "Stored locally on this device to receive feedback emails.",
    .feedbackSubjectHeader: "Subject",
    .feedbackSubjectPlaceholder: "One-line summary of the issue or idea",
    .feedbackDetailsHeader: "Details",
    .feedbackDetailsPlaceholder: "Steps to reproduce, expected behavior, actual result…",
    .feedbackAddImages: "Add Screenshots",
    .feedbackRemoveImageAccessibility: "Remove Image",
    .feedbackImagesFooter: "Up to 6 screenshots attached to the email.",
    .feedbackIncludeDiagnostics: "Include Playback & Library Diagnostics",
    .feedbackIncludeRecentLogs: "Attach recent ~10 min diagnostic logs",
    .feedbackIncludeRecentLogsFooter:
      "Logs stay in memory with zero routine disk writes; passwords and tokens are automatically redacted.",
    .feedbackGmailShareHint:
      "Recipient email copied — select Gmail in the share sheet, paste To:, and confirm Subject.",
    .feedbackGmailPreShareNote:
      "Without Apple Mail configured, feedback opens via the share sheet and copies the recipient email for you to paste into Gmail.",
    .feedbackNoMailApp:
      "Could not open an email app. Please install Gmail or configure Apple Mail.",
    .feedbackSendButton: "Send",
    .feedbackSentBanner: "Feedback sent, thank you!",
    .feedbackSavedDraftBanner: "Saved as draft",
    .feedbackSendFailedBanner: "Failed to send; please try again later",
    .feedbackMailOpenedCopied: "Opened Mail app; feedback also copied to clipboard",
    .feedbackMailOpenedWithImages:
      "Opened Mail app; please attach screenshots manually (text copied)",
    .feedbackNoMailCopied: "No Mail app found; feedback copied to clipboard",
    .feedbackCopiedOnly: "Feedback copied to clipboard",
    .metadataBackingSuffix: " (Backing Track)",
    .metadataRestoreDefault: "Restore Embedded Tags",
    .metadataRestoredBanner: "Restored embedded tags for “%@”",
    .metadataBatchTitle: "Batch Edit Tags (%d files)",
    .metadataSingleTitle: "Edit Tags",
    .metadataChooseCover: "Choose Cover Image",
    .metadataRevertCover: "Revert Cover Change",
    .metadataBatchCoverHint: "Cover will be applied to all %d files",
    .metadataFieldTitle: "Title",
    .metadataFieldArtist: "Artist",
    .metadataFieldAlbum: "Album",
    .metadataFieldAlbumArtist: "Album Artist",
    .metadataFieldYear: "Year",
    .metadataFieldGenre: "Genre",
    .metadataFieldTrackNumber: "Track #",
    .metadataLockedTitle: "Title (locked in batch mode)",
    .metadataLockedTrackNumber: "Track # (locked in batch mode)",
    .metadataOnlineSearching: "Searching open music catalogs…",
    .metadataOnlineMatchButton: "Auto-Match Tags & Cover Online",
    .metadataKeepBackingToggle: "Keep “(Backing Track)” suffix in title",
    .metadataMatchesFound: "%d matches found (tap to stage, then tap Save above)",
    .metadataNoMatches: "No matches found. Try refining the search terms.",
    .metadataOnlineHeader: "Online Lookup",
    .metadataOnlineFooter:
      "Uses MusicBrainz, Cover Art Archive, and iTunes with no account or API key.",
    .metadataTagsHeader: "Tags",
    .metadataBatchFooter:
      "Only non-empty fields are written to all files; Title and Track # remain unchanged.",
    .metadataFileHeader: "File",
    .metadataFileName: "File Name",
    .metadataFolder: "Folder",
    .metadataDuration: "Duration",
    .metadataSize: "Size",
    .metadataFileDetailsButton: "Media File Details",
    .metadataPlaceholderLocked: "(Keep per-track value)",
    .metadataPlaceholderMixed: "(Multiple values — leave blank to keep)",
    .metadataImageReadError: "Could not read selected image",
    .metadataImageInvalidError: "Selected file is not a valid image",
    .metadataSavedCoverFailedBanner: "Tags saved, but cover download failed",
    .metadataSavedBanner: "Saved “%@”",
    .metadataCandidateSingle: "Single",
    .metadataCandidateStaged: "Staged · Tap Save above",
    .fileDetailsTitle: "Media File Details",
    .fileDetailsSectionFile: "File",
    .fileDetailsRelativePath: "Relative Path",
    .fileDetailsFileSize: "File Size",
    .fileDetailsModifiedAt: "Modified",
    .fileDetailsSectionMedia: "Media",
    .fileDetailsSectionAudio: "Audio",
    .fileDetailsLoading: "Reading…",
    .fileDetailsFormat: "Format",
    .fileDetailsSampleRate: "Sample Rate",
    .fileDetailsBitDepth: "Bit Depth",
    .fileDetailsBitrate: "Bitrate",
    .fileDetailsChannels: "Channels",
    .fileDetailsResolution: "Resolution",
    .fileDetailsSectionPractice: "Practice",
    .fileDetailsBpmUnset: "Not Detected",
    .fileDetailsMono: "Mono",
    .fileDetailsStereo: "Stereo",
    .fileDetailsChannelsCount: "%d channels",

    // Stem Engine & Model Manager Errors
    .stemModelDownloadFailedFallback:
      "Unable to download HTDemucs model. Please check your network and try again.",
    .stemModelHttpStatus: "Server returned HTTP %d",
    .stemModelInvalidFile: "Validation failed: downloaded model is incomplete or invalid (%lld KB)",
    .stemModelInstallFailed: "Model installation failed: %@",
    .stemErrModelNotReady:
      "HTDemucs 6s model is not downloaded yet. Please download the model (~105 MB) first.",
    .stemErrUnreadableAudio: "Unable to open audio file: %@",
    .stemErrDecodingFailed: "Unable to decode audio track: %@",
    .stemErrEmptyAudio: "This audio track has no separable audio data",
    .stemErrInferenceFailed: "HTDemucs stem separation failed: %@",
    .stemErrWriteFailed: "Unable to write stem cache: %@",
    .stemErrPcmIncomplete: "Temporary PCM file is incomplete",
    .stemErrCacheVerifyFailed: "Stem cache verification failed",
    .stemErrModelLoadFailed: "Failed to load model: %@",
    .stemErrUnsupportedAudioFormat: "Unsupported audio format",
    .stemErrCreateConverterFailed: "Unable to create audio converter",
    .stemErrAllocBufferFailed: "Unable to allocate audio buffer",
    .stemErrCreatePcmFailed: "Unable to create temporary PCM file",
    .stemErrConverterFailed: "Audio converter error",

    // LAN Web Studio (HTML + JS)
    .webTitle: "Play · Web Studio",
    .webStatusConnecting: "Connecting…",
    .webTabTracks: "Tracks",
    .webTabPlaylists: "Playlists",
    .webTabPractice: "Practice",
    .webForgetPinTitle: "Forget PIN",
    .webDropLead: "Drop audio or video files here",
    .webDropOr: "or",
    .webChooseFiles: "Choose files…",
    .webSearchPlaceholder: "Search title, artist, album, genre…",
    .webFilterAll: "All",
    .webFilterAudio: "Audio",
    .webFilterVideo: "Video",
    .webColTitle: "Title",
    .webColAlbum: "Album",
    .webColTime: "Time",
    .webColAdded: "Added",
    .webNewPlaylistPlaceholder: "New playlist",
    .webPracticePlaylistCheckbox: "Practice playlist",
    .webSelectPlaylistEmpty: "Select or create a playlist",
    .webFilterTracksPlaceholder: "Filter tracks…",
    .webLoadInPlayer: "▶ Load in player",
    .webPresetHeading: "Preset",
    .webSpeedLabel: "Speed",
    .webPitchLabel: "Pitch",
    .webLoopA: "Loop A",
    .webLoopB: "Loop B",
    .webSetA: "Set A",
    .webSetB: "Set B",
    .webLoopEnabled: "Loop enabled",
    .webTargetRepeats: "Target repeats (0 = endless)",
    .webSavePreset: "Save preset",
    .webBrowserPreviewNote: "Browser preview applies speed + A/B loop.",
    .webBookmarksHeading: "Bookmarks",
    .webBookmarkPlaceholder: "Label (e.g. Chorus)",
    .webAddAtAb: "Add at A/B",
    .webAddAtPlayhead: "Add at playhead",
    .webNothingPlaying: "Nothing playing",
    .webPinTitle: "Enter Studio PIN",
    .webPinSubtitle: "Shown in Play › Settings › LAN Web Studio on your iPhone/iPad.",
    .webPinUnlock: "Unlock",
    .webPinWrong: "Wrong PIN, try again",
    .webPinForgotten: "PIN forgotten",
    .webEditMetadataTitle: "Edit metadata",
    .webFindOnline: "Find online",
    .webResetToTags: "Reset to tags",
    .webAddToPlaylistTitle: "Add to playlist",
    .webStatusFormat: "{platform} · v{version} · {tracks} tracks · {playlists} playlists",
    .webItemsCount: "{n} items",
    .webNoMatches: "No matches",
    .webLibraryEmpty: "Library is empty — drop some files above",
    .webChipEdited: "edited",
    .webChipVideo: "video",
    .webChipPractice: "practice",
    .webChipMissing: "missing",
    .webChipPreset: "preset",
    .webPreviewTitle: "Preview",
    .webUploadQueued: "Queued",
    .webUploadUnsupported: "Unsupported",
    .webUploadAdded: "Added",
    .webUploadSaved: "Saved",
    .webUploadErrorPrefix: "Error ",
    .webUploadNetworkError: "Network error",
    .webMustBeNumber: "{field} must be a number",
    .webSavedToast: "Saved",
    .webResetConfirm: "Discard all edits and go back to the embedded tags?",
    .webResetToast: "Reset to tags",
    .webSearchingOnline: "Searching MusicBrainz / iTunes…",
    .webNoCandidates: "No candidates found.",
    .webAppliedToast: "Applied",
    .webNoPlaylistsYet: "No playlists yet — create one in the Playlists tab.",
    .webAddedToPlaylistToast: "Added to playlist",
    .webNoPlaylistsShort: "No playlists",
    .webPlaylistItemsSummary: "{n} items · {duration}",
    .webFindTrackPlaceholder: "Find a track to add…",
    .webMoveUpTitle: "Move up",
    .webMoveDownTitle: "Move down",
    .webCopyPresetTitle: "Copy track preset to this item",
    .webClearPresetTitle: "Clear item preset",
    .webEmptyPlaylist: "Empty playlist",
    .webDeletePlaylistConfirm: "Delete playlist “{name}”?",
    .webNoSavedPresetToast: "Track has no saved preset yet",
    .webPresetCopiedToast: "Preset copied",
    .webChooseTrackPlaceholder: "— choose a track —",
    .webLoopMarkerFormatError: "Loop markers must look like m:ss.mmm",
    .webChooseTrackFirstError: "Choose a track first",
    .webLoadTrackFirstError: "Load this track in the player first",
    .webPresetSavedToast: "Preset saved",
    .webPresetClearedToast: "Preset cleared (neutral)",
    .webPresetResetToast: "Preset reset",
    .webJumpTitle: "Jump",
    .webUseAsLoopTitle: "Use as loop",
    .webNoBookmarksYet: "No bookmarks yet",
    .webDefaultCueLabel: "Cue",
    .webSetLoopAFirstError: "Set loop A first",
    .webOfflineStatus: "Offline — is Play open with Web Studio on?",
    .webMissingTrack: "Missing track",
    .webErrLoopOrder: "Loop B must be after A",
    .webErrLoopTooShort: "Loop must span at least 200 ms",
    .webErrLoopNeedsAB: "Enabled loop needs both A and B",
    .webErrUnsupportedFileType: "Unsupported file type .%@",
    .webErrTooManyFiles: "Too many files named %@",
    .webErrMetadataLookupUnavailable: "Online metadata lookup unavailable",

    // Guitar Tone Studio (NAM + IR + TONE3000)
    .toneHeaderTitle: "Amp",
    .toneLiveOn: "Live",
    .toneLiveOff: "Muted",
    .toneNoInterfaceShort: "No Interface",
    .toneFeedbackGuardTitle: "Feedback Safety Mute",
    .toneFeedbackGuardMessage:
      "No USB audio interface or wired headphones detected. Plug in your Audient / RØDE interface, or audition tones safely using the DI Looper below.",
    .toneMicPermissionDenied:
      "Audio input permission is required. Enable Microphone access for Play in iOS Settings.",
    .toneTunerTitle: "Tuner",
    .toneTunerMute: "Mute",
    .toneTunerInTune: "In Tune",
    .toneTunerWaiting: "Pluck a string…",
    .tonePresetUnsaved: "Modified (unsaved)",
    .tonePresetSavedHint: "Saved · Ready in Practice Mode",
    .tonePresetSaveAs: "Save As New Preset",
    .tonePresetSaveAsPlaceholder: "e.g. Bocchi Chorus Lead",
    .tonePresetRevert: "Revert Unsaved Edits",
    .tonePresetRevertShort: "Revert",
    .tonePresetRevertedBanner: "Reverted \"%@\"",
    .tonePresetResetFactory: "Reset Factory Defaults",
    .tonePresetDeleteConfirmTitle: "Delete Preset \"%@\"?",
    .tonePresetDeleteConfirmMsg:
      "Deletes this custom preset only. Downloaded NAM and IR files stay in cache.",
    .tonePresetSavedBanner: "Saved preset \"%@\"",
    .tonePresetPickerTitle: "Tone Presets",
    .tonePresetTabBuiltIn: "Built-in",
    .tonePresetTabCustom: "Custom",
    .tonePresetBuiltInBadge: "Built-in",
    .tonePresetCustomBadge: "Custom",
    .tonePresetBuiltInReadOnlyHint: "Read-only built-in · Tap Save As to keep tweaks",
    .tonePresetBuiltInUnsaved: "Built-in tweaked · Save As custom",
    .tonePresetSaveAsShort: "Save As",
    .tonePresetPickerBuiltInNotice:
      "Built-in presets are protected and cannot be edited or deleted. Tap copy to Save As custom.",
    .tonePresetCustomEmptyTitle: "No Custom Presets Yet",
    .tonePresetCustomEmptyHint:
      "Tweak any built-in tone and tap Save As, or import a .playtone file to build your own list.",
    .tonePresetSaveCurrentAsCustom: "Save Current Tone as Custom",
    .tonePresetActiveBadge: "Active",
    .toneBlockGate: "Gate",
    .toneBlockDrive: "Drive",
    .toneBlockNam: "NAM",
    .toneBlockCab: "IR Cab",
    .toneBlockEq: "EQ",
    .toneBlockSpace: "Space",
    .toneGateTitle: "Input & Noise Gate",
    .toneGateThreshold: "Threshold",
    .toneGateRelease: "Release",
    .toneCalibrateLink: "Interface Channel & dBu Calibration",
    .toneDriveTitle: "Overdrive / Boost (Circuit & Pedal NAM)",
    .toneDriveModeTS808: "TS808",
    .toneDriveModeBD2: "BD-2",
    .toneDriveModeRAT: "RAT",
    .toneDriveModeCleanBoost: "Boost",
    .toneDriveModePedalNam: "Pedal NAM",
    .toneDriveAmount: "Drive",
    .toneDriveTone: "Tone",
    .toneDriveLevel: "Level",
    .tonePedalNamInput: "Pedal Input Trim",
    .tonePedalNamMix: "Pedal Mix",
    .tonePedalNamTone: "Pedal Tone",
    .toneGearStagesHeader: "Channel / Gain Stage",
    .toneFamilyStageCount: "%d stages",
    .tonePickBuiltInPedal: "Built-in / Local Pedals",
    .toneNamTitle: "NAM Neural Amp Head",
    .tonePickBuiltInAmp: "Built-in / Local Amps",
    .toneOpenTone3000: "Browse TONE3000",
    .toneImportLocalFile: "Import File",
    .toneInputTrim: "Amp Input Trim",
    .toneOutputLevel: "Amp Output",
    .toneSlimQuality: "A2 Precision Tier",
    .toneCabTitle: "Zero-Latency IR Cabinet",
    .toneCabFullRigHint: "This NAM is a Full Rig (includes cab). Bypassing IR is recommended.",
    .tonePickBuiltInIr: "Built-in / Local IRs",
    .toneCabHpf: "Low Cut (HPF)",
    .toneCabLpf: "High Cut (LPF)",
    .toneCabSteepLpf: "Steep 48 dB/oct LPF",
    .toneCabLevel: "Cab Level",
    .toneEqTitle: "4-Band Tone Stack & Post-Comp",
    .toneEqBass: "Bass",
    .toneEqMid: "Mid",
    .toneEqTreble: "Treble",
    .toneEqPresence: "Presence",
    .toneCompEnable: "Post Optical Compressor",
    .toneCompThreshold: "Comp Threshold",
    .toneCompRatio: "Comp Ratio",
    .toneSpaceTitle: "Stereo Delay & Reverb",
    .toneDelayEnable: "Stereo Delay",
    .toneDelayPingPong: "Ping-Pong",
    .toneDelaySyncBpm: "Sync Track BPM",
    .toneDelayTime: "Delay Time",
    .toneDelayFeedback: "Feedback",
    .toneDelayTone: "Delay Tone",
    .toneDelayMix: "Delay Mix",
    .toneReverbEnable: "Plate Reverb",
    .toneReverbDecay: "Decay",
    .toneReverbDamping: "Damping",
    .toneReverbMix: "Reverb Mix",
    .toneAuditionTitle: "DI Audition Looper (Hands-Free)",
    .toneAuditionSubtitle: "Loop a built-in or recorded dry guitar riff while dialing NAM & IRs",
    .toneAuditionStop: "Stop",
    .toneAuditionJRock: "Rock",
    .toneAuditionLead: "Lead",
    .toneAuditionBlues: "Blues",
    .toneAuditionClean: "Clean",
    .toneAuditionRecord: "Rec DI",
    .toneAuditionStopRec: "Stop Rec",
    .toneAuditionPlayRec: "My DI",
    .toneIoSheetTitle: "Interface I/O & Calibration",
    .toneIoRouteHeader: "Active Audio Route",
    .toneIoInterfacePresets: "Hardware Quick Calibration",
    .toneIoChannelHeader: "Instrument Input Channel",
    .toneIoBufferHeader: "I/O Buffer Size (Lower = Less Latency)",
    .toneIoDbuHeader: "Interface 0 dBFS Calibration",
    .toneIoCalibrateNamToggle: "Auto-align .nam input_level_dbu",
    .toneIoSpeakerOverride: "Allow built-in speaker output (feedback risk)",
    .toneAssetPickerAmpTitle: "Choose NAM Amp Head",
    .toneAssetPickerPedalTitle: "Choose Pedal NAM",
    .toneAssetPickerIrTitle: "Choose Cabinet IR (.wav)",
    .toneAssetSectionBuiltIn: "Built-in Classic Pack (with notes)",
    .toneAssetSectionCustom: "TONE3000 Cache & Imported",
    .tone3000Title: "TONE3000 Library",
    .tone3000Connected: "Connected via OAuth 2.0 PKCE",
    .tone3000SetupTitle: "Connect Your TONE3000 Account",
    .tone3000SetupSubtitle:
      "Create a Publishable Key (t3k_pub_...) at tone3000.com › Settings › API Keys and add Redirect URI miniplayer://oauth/tone3000. Stored strictly in your iPhone Keychain.",
    .tone3000KeyPlaceholder: "Paste t3k_pub_... Publishable Key",
    .tone3000CopyRedirect: "Copy Redirect URI",
    .tone3000SignIn: "Sign in with TONE3000",
    .tone3000SignOut: "Sign Out",
    .tone3000WebPicker: "Web Picker",
    .tone3000SearchPlaceholder: "Search amps, pedals, IRs (e.g. JCM800, Twin)",
    .tone3000FeedTrending: "Trending",
    .tone3000FeedLatest: "Latest",
    .tone3000FeedFavorites: "Favorites",
    .tone3000FeedDownloaded: "Downloaded",
    .tone3000LoadVariant: "Load",
    .tone3000Downloading: "Downloading model…",
    .tone3000QuickSearchHeader: "Bocchi / John Mayer Quick Search",
    .tone3000DownloadPack: "Download Pack (%d)",
    .tone3000DownloadingPackProgress: "Downloading %d/%d…",
    .tone3000PackLoadedBanner: "Imported \"%@\" (%d stages)",
    .tonePracticeGuitarOn: "Guitar",
    .tonePracticeGuitarOff: "Guitar Off",
    .tonePracticePanelTitle: "Guitar Tone Presets",
    .tonePracticeOpenStudio: "Edit in Amp Tab",
    .tonePracticeGuitarLevel: "Live Guitar Level",
    .tonePracticeBackingLevel: "Backing Track Level",
    .tonePracticeBindTrack: "Remember preset for this track",
    .tonePracticeBoundBanner: "Bound \"%@\" as default tone for this track",
    .tonePracticeUnboundBanner: "Cleared track default tone binding",
    .tonePresetExportCurrent: "Export Preset (.playtone.json)",
    .tonePresetExportAll: "Export All Presets (.playtone.json)",
    .tonePresetImportFile: "Import Preset / Arrangement",
    .tonePresetImportedBanner: "Imported %d tone preset(s)",
    .toneArrangementTitle: "Song Tone Arrangement",
    .toneArrangementAutoSwitch: "Auto-Switch",
    .toneArrangementAddSection: "Add Section Here",
    .toneArrangementSectionPlaceholder: "e.g. Intro / Solo / Chorus",
    .toneArrangementEmptyHint:
      "Add dividers at the playhead to split this song into sections for section looping and seamless 20ms tone switching",
    .toneArrangementExport: "Export",
    .toneArrangementImport: "Import",
    .toneArrangementImportedBanner: "Imported %d song arrangement(s)",
    .toneArrangementAddedBanner: "Added section \"%@\" → %@",
    .toneArrangementDeleteSection: "Delete Section",
    .toneRouteWiredShort: "Wired",
    .toneFilterAll: "All",
    .toneFilterAmp: "Amp",
    .toneFilterFullRig: "Full Rig",
    .toneFilterPedal: "Pedal",
    .toneFilterIR: "IR",
    .toneErrFileTooLarge: "File exceeds 64 MB safety limit",
    .toneErrUnsupportedToneFile: "Unsupported tone file (expected .nam or .wav)",
    .toneErrUnsupportedSchema: "Unsupported preset or arrangement schema",
  ]

  // MARK: - Japanese (`ja`)

  public static let ja: [L10nKey: String] = [
    // Common
    .cancel: "キャンセル",
    .save: "保存",
    .done: "完了",
    .ok: "OK",
    .close: "閉じる",
    .create: "作成",
    .add: "追加",
    .remove: "削除",
    .delete: "削除",
    .rename: "名前を変更",
    .reset: "リセット",
    .retry: "再試行",
    .apply: "適用",
    .play: "再生",
    .pause: "一時停止",
    .unknown: "不明",
    .more: "その他",

    // Language settings
    .settingsLanguageSection: "言語",
    .settingsLanguageTitle: "表示言語",
    .settingsLanguageFooter: "再起動せずに即時反映され、LAN Web スタジオにも連動します。",
    .languageSystem: "システムに従う",

    // Root tabs & notices
    .tabLibrary: "ライブラリ",
    .tabPlaylists: "プレイリスト",
    .tabTone: "アンプ",
    .playbackNoticeTitle: "再生のお知らせ",

    // Library tabs & headers
    .libraryTabFolders: "フォルダ",
    .libraryTabAlbums: "アルバム",
    .libraryTabArtists: "アーティスト",
    .libraryTabVideos: "ビデオ",
    .librarySettingsAccessibility: "設定",
    .libraryScanning: "スキャン中…",
    .libraryBatchProgress: "一括補完 %d/%d",
    .libraryRootFoldersHeader: "追加済みフォルダ (%d) · 階層表示",
    .libraryFlatFoldersHeader: "フラット表示 · %d フォルダ",
    .libraryRootBreadcrumb: "ルート",
    .libraryEmptyFoldersTitle: "指定したローカルフォルダのみをスキャン",
    .libraryEmptyFoldersMessage:
      "右下のボタンから「ファイル」アプリ、iCloud Drive、または USB ストレージのフォルダを追加するか、「設定 › LAN Web スタジオ」からパソコン経由でアップロードできます。",
    .libraryEmptyFlatTitle: "ファイルがありません",
    .libraryEmptyFlatMessage: "右下のボタンからローカルフォルダを追加してください。",
    .libraryEmptyFolderSingle: "このフォルダは空です",
    .libraryEmptyVideosTitle: "ビデオがありません",
    .libraryEmptyFilesTitle: "ファイルがありません",
    .libraryEmptyTracksMessage:
      "「フォルダ」からローカルフォルダを追加するか、「設定 › LAN Web スタジオ」からアップロードしてください。練習フォルダおよび自動分類除外フォルダのファイルは表示されません。",
    .libraryEmptyAlbumsTitle: "アルバムがありません",
    .libraryEmptyAlbumsMessage:
      "アルバムはタグから自動分類されます。練習フォルダと自動分類除外フォルダのファイルは表示されません。",
    .libraryEmptyArtistsTitle: "アーティストがありません",
    .libraryEmptyArtistsMessage:
      "アーティストはタグから自動分類されます。練習フォルダと自動分類除外フォルダのファイルは表示されません。",
    .libraryAddFolderAccessibility: "フォルダを追加",
    .libraryFolderMenuAccessibility: "フォルダメニュー",
    .libraryCurrentFolderMenuAccessibility: "現在のフォルダメニュー",
    .librarySubfolderMenuAccessibility: "サブフォルダメニュー",
    .libraryBackParentAccessibility: "上の階層へ戻る",
    .libraryToggleTreeToFlatAccessibility: "現在階層表示です。タップしてフラット表示へ切替",
    .libraryToggleFlatToTreeAccessibility: "現在フラット表示です。タップして階層表示へ切替",
    .libraryDocumentsRootName: "この iPhone 内 · Play",

    // Sort orders & unknown metadata fallbacks
    .sortTitle: "タイトル",
    .sortArtist: "アーティスト",
    .sortAlbum: "アルバム",
    .sortRecentlyAdded: "追加日",
    .sortDuration: "再生時間",
    .sortBpm: "BPM",
    .unknownAlbum: "不明なアルバム",
    .unknownArtist: "不明なアーティスト",
    .untitledPlaylist: "無題",

    // Badges & folder rules
    .badgePractice: "練習",
    .badgePracticeFolder: "練習フォルダ",
    .badgeExcludedFromGrouping: "自動分類除外",
    .badgeOffline: "未接続",
    .folderBannerPractice: "練習フォルダ：このフォルダ内の曲や動画を再生すると練習ワークベンチが自動で開きます",
    .folderBannerExcluded: "自動分類除外：このフォルダ内のファイルはアルバム・アーティスト・ビデオに表示されません",
    .folderActionSetPractice: "練習フォルダに設定",
    .folderActionUnsetPractice: "練習フォルダを解除",
    .folderActionPracticeInheritedSubtitle: "上位フォルダの練習ルールを継承中",
    .folderActionPracticeSubtitle: "フォルダ内の曲を再生すると練習ワークベンチを自動で開きます",
    .folderActionSetExclude: "自動分類から除外",
    .folderActionUnsetExclude: "自動分類の除外を解除",
    .folderActionExcludeSubtitle: "アルバム・アーティスト・ビデオタブから非表示にします",
    .folderActionAddAllToPlaylist: "すべてプレイリストに追加",
    .folderActionAddAllSubtitle: "%d 件のメディアをリストに追加",
    .folderActionEmptySubtitle: "フォルダは空です",
    .folderActionCancelBatch: "一括補完をキャンセル (%d/%d)",
    .folderActionBatchAutoMatch: "タグとアートワークを一括自動補完",
    .folderActionBatchAutoMatchSubtitle: "キー不要で MusicBrainz / iTunes から検索",
    .folderActionBatchEdit: "タグを一括編集",
    .folderActionRescanRoot: "差分再スキャン",
    .folderActionRemoveRoot: "このルートフォルダを解除",
    .folderActionRemoveRootSubtitle: "ライブラリ索引のみ解除し、本体ファイルは削除しません",
    .folderRemoveConfirmTitle: "「%@」を解除しますか？",
    .folderRemoveConfirmMessage: "Play のライブラリ索引から外すだけで、端末や外部ストレージの実ファイルは一切削除されません。",
    .folderRemoveConfirmButton: "索引を解除",
    .folderRemovedBanner: "「%@」を解除しました",
    .swipePractice: "練習",
    .swipeUnsetPractice: "練習解除",
    .swipeRemove: "解除",
    .swipeRescan: "再スキャン",
    .swipeTags: "タグ",
    .swipeRename: "名前変更",
    .swipeDelete: "削除",

    // Counts & metadata displays
    .mediaCount: "%d 件のメディア",
    .subfolderStatsWithSubs: "%d 件 · %d サブフォルダ",
    .subfolderStatsOnlyMedia: "%d 件",
    .tracksCountShort: "%d 曲",
    .filesCountShort: "%d ファイル",
    .albumTracksSummary: "%d 曲 · %@",
    .artistAlbumsTracksSummary: "%d アルバム · %d 曲",
    .artistAlbumsHeader: "アルバム",
    .artistSongsHeader: "曲 (%d)",
    .albumMenuAccessibility: "アルバムメニュー",
    .albumPlayAll: "すべて再生",
    .albumPracticePlay: "練習再生",
    .albumAutoIdentifyTitle: "全曲をオンラインで自動識別",
    .albumAutoIdentifySubtitle:
      "キー不要で MusicBrainz / iTunes / LRCLIB を検索し、タイトル・アルバム・高画質アートワークを一括補完",
    .albumCancelBatch: "一括補完をキャンセル",
    .albumBatchAutoMatch: "オンライン一括自動補完",
    .albumBatchEdit: "アルバムタグを一括編集",
    .addAllToPlaylistTitle: "プレイリストに追加",
    .addToPlaylistSelectedCount: "%d 件のメディアを選択中",
    .addToPlaylistMenuLabel: "プレイリスト / 練習リストに追加",
    .newPlaylistAction: "新規プレイリスト",
    .newPlaylistEllipsis: "新規プレイリスト…",
    .newPracticePlaylistAction: "新規練習リスト",
    .newPracticePlaylistEllipsis: "新規練習リスト…",
    .practicePlaylistPrefix: "練習 · %@",
    .trackMenuEditTags: "タグ情報を編集",
    .trackMenuDetectBpm: "BPM を検出",

    // Playlists
    .playlistTabAll: "すべて",
    .playlistTabPractice: "練習リスト",
    .playlistTabBookmarks: "区間しおり付き",
    .playlistExportM3u8: ".m3u8 を書き出し",
    .playlistFabAccessibility: "新規プレイリストまたは練習リストを作成",
    .playlistMenuAccessibility: "プレイリストメニュー",
    .playlistItemMenuAccessibility: "曲メニュー",
    .playlistNewTitle: "新規プレイリスト",
    .playlistNewSubtitle: "通常のプレイリスト、または速度・移調・A-B 区間を記憶する練習リストを作成します",
    .playlistNewWithFilesSubtitle: "%d 件のファイルを追加します",
    .playlistNewWithFilesPracticeSubtitle: "%d 件のファイルを追加し、再生時に練習モードを自動で開きます",
    .playlistNewPlaceholder: "例：今週のバンド練習セットリスト",
    .playlistTogglePracticeTitle: "練習リストにする",
    .playlistTogglePracticeSubtitle: "再生時に練習ワークベンチを自動で開く",
    .playlistCreatedBanner: "「%@」を作成しました",
    .playlistRenameTitle: "プレイリスト名を変更",
    .playlistRenameSubtitle: "表示名を変更します",
    .playlistRenamePlaceholder: "リスト名",
    .playlistRenamedBanner: "「%@」に変更しました",
    .playlistDeleteTitle: "「%@」を削除しますか？",
    .playlistDeleteMessage: "プレイリスト本体のみ削除されます。メディアファイルは削除されません。",
    .playlistDeleteSubtitle: "リストのみ削除し、ファイルは保持します",
    .playlistDeleteButton: "リストを削除",
    .playlistDeletedBanner: "「%@」を削除しました",
    .playlistSwitchToNormal: "通常プレイリストに切替",
    .playlistSetAsPractice: "練習リストに設定",
    .playlistSwitchPracticeSubtitle: "リスト内の曲を再生すると練習ワークベンチを自動で開きます",
    .playlistEmptyPracticeTitle: "練習リストがありません",
    .playlistEmptyAllTitle: "プレイリストがありません",
    .playlistEmptyMessage:
      "練習リストは曲ごとに速度・キー・A-B ループを保存し、再生時に練習ワークベンチを自動で開きます。右下の + から作成できます。",
    .playlistItemsCount: "%d 件のメディア",
    .playlistItemsWithBookmarks: "%d 件 · %d 個の区間しおり",
    .playlistItemsNormalSuffix: "%d 件 · 通常プレイリスト",
    .playlistItemsPracticeSuffix: "%d 件 · 練習リスト",
    .playlistChipSemitones: "%+.0f 半音",
    .playlistChipAbPreset: "A-B プリセット",
    .playlistBookmarksEmptyTitle: "区間しおりがありません",
    .playlistBookmarksEmptyMessage:
      "保存された A-B 区間しおりはまだありません。再生画面で練習モードを開き、A/B 点を設定して保存するとここからワンタップで呼び出せます。",
    .playlistTrackCuesCount: "%@ · %d 区間",
    .playlistDeletedEmptyTitle: "プレイリストは削除されました",
    .playlistDetailPracticeModeTitle: "練習リストモード",
    .playlistDetailPracticeModeSubtitle: "リスト内の音声・レッスン動画を再生すると練習ワークベンチを自動で開きます",
    .playlistDetailAddTracks: "曲を追加",
    .playlistDetailEmptyTitle: "曲がまだありません",
    .playlistDetailEmptyMessage: "上の「曲を追加」からライブラリ内の音声や動画を選択してください。",
    .playlistDetailRemovedTrackBanner: "リストから「%@」を削除しました",
    .playlistDetailMissingFile: "ファイルが見つかりません（フォルダ未接続）",
    .playlistDetailAddTracksMenu: "曲や動画を追加",
    .playlistDetailMoveUp: "1つ上へ移動",
    .playlistDetailMoveDown: "1つ下へ移動",
    .playlistDetailResetPreset: "練習プリセットをリセット",
    .playlistDetailRemoveFromList: "リストから削除",
    .trackPickerPlaceholder: "曲や動画を絞り込み…",
    .trackPickerTitle: "音声または動画を追加",
    .trackPickerAddCount: "追加 (%d)",

    // AppModel banners & diagnostics
    .bannerOfflineRoots: "オフライン：%@",
    .bannerAddedFolder: "「%@」を追加しました",
    .bannerAddFolderFailed: "フォルダを追加できませんでした：%@",
    .bannerRescannedRoot: "「%@」を再スキャンしました：%d 件更新",
    .bannerFolderPracticeOn: "練習フォルダに設定しました",
    .bannerFolderPracticeOff: "練習フォルダを解除しました",
    .bannerFolderExcludeOn: "自動分類から除外しました",
    .bannerFolderExcludeOff: "自動分類の除外を解除しました",
    .bannerBpmNotDetected: "「%@」の安定したビートを検出できませんでした。タップ計測をお試しください。",
    .bannerCandidateApplied: "「%@」を更新しました",
    .bannerBatchUpdatedTags: "%d ファイルのタグを一括更新しました",
    .bannerBatchMatchDone: "一括補完が完了しました：%d/%d 件一致",
    .bannerCachesCleared: "ローカルキャッシュを削除しました",
    .bannerAddedToPlaylist: "「%@」に追加しました",
    .bannerAddedTracksToPlaylist: "%d ファイルを「%@」に追加しました",
    .bannerBookmarkSaved: "区間しおり「%@」を保存しました",
    .bannerBookmarkUpdated: "現在の A-B で「%@」を更新しました",
    .diagnosticsHeader: "診断情報 (Play iOS)",
    .diagnosticsAppLine: "アプリ：Play iOS %@ (%@)",
    .diagnosticsDeviceLine: "端末：%@ iOS %@",
    .diagnosticsLibraryLine: "ライブラリ：%d ファイル、%d ルート、%d リスト、%d フォルダ設定",
    .diagnosticsNowPlayingLine: "再生中：%@ [%@]",
    .diagnosticsPracticeLine: "練習モード：%@、速度 %.2fx、移調 %+.2f、ループ %@",
    .diagnosticsStemsLine: "ステム：%@、原音ミックス=%@",
    .diagnosticsOn: "オン",
    .diagnosticsOff: "オフ",
    .diagnosticsReady: "準備完了",
    .diagnosticsNone: "なし",

    // Repeat modes & playback
    .repeatAll: "全曲リピート",
    .repeatOne: "1曲リピート",
    .repeatOff: "リピートなし",
    .playbackPracticeLooping: "A-B ループ中",
    .playbackStemMixActive: "ステムミックス",
    .playbackStemDownloadFailed: "モデルのダウンロードに失敗しました：%@",
    .playbackStemCacheCorrupt: "ステムキャッシュが破損しています。再試行してください",
    .practiceVideoAudioUnavailable: "この動画には処理できる音声トラックがないため、ステム分離と移調は使用できません",
    .playbackTrackUnavailable: "「%@」を利用できません（フォルダ未接続？）",
    .playbackCustomVideoDecodeFailed: "「%@」をデコードできません（%@ 動画）",
    .playbackVideoPlayFailed: "「%@」を再生できません：%@",
    .playbackUnsupportedVideoFormat: "非対応の動画形式",
    .miniPlayerNextAccessibility: "次の曲",

    // Now Playing & Lyrics & Queue & Sleep Timer
    .nowPlayingTitle: "再生中",
    .nowPlayingPracticeExitPill: "練習モード · タップで終了",
    .nowPlayingEmptyTitle: "再生中の項目はありません",
    .nowPlayingEmptyMessage: "ライブラリから曲や動画を選択してください。",
    .nowPlayingCollapseAccessibility: "閉じる",
    .nowPlayingFullscreenAccessibility: "全画面表示",
    .nowPlayingSleepTimer: "スリープタイマー",
    .nowPlayingQueueTitle: "再生キュー",
    .nowPlayingVideoSeekMode: "動画ループシーク方式",
    .nowPlayingVideoSeekAuto: "自動高速",
    .nowPlayingVideoSeekPrecise: "精密フレーム",
    .nowPlayingFileDetails: "ファイル詳細",
    .nowPlayingShowLyricsAccessibility: "歌詞を表示",
    .nowPlayingHideLyricsAccessibility: "歌詞を隠す",
    .nowPlayingLyricsPill: "歌詞",
    .nowPlayingShuffleOnAccessibility: "シャッフル：オン",
    .nowPlayingShuffleOffAccessibility: "シャッフル：オフ",
    .nowPlayingPreviousAccessibility: "前の曲",
    .nowPlayingEnterPracticeAccessibility: "練習モードに入る",
    .nowPlayingCountInActive: "カウント中",
    .nowPlayingCountInBadge: "4拍カウント",
    .nowPlayingRestartFromAAccessibility: "A 点へ戻る（ダブルタップで先頭へ）",
    .nowPlayingRewind5sAccessibility: "5秒戻る",
    .nowPlayingForward5sAccessibility: "5秒進む",
    .nowPlayingProgressAccessibility: "再生位置",
    .videoZoomReset: "%.1fx · リセット",
    .videoMirrorBadge: "左右反転",
    .videoSurfaceAccessibility: "動画画面：ピンチで拡大縮小、タップで再生または一時停止",
    .videoExitFullscreenAccessibility: "全画面を終了",
    .lyricsEmpty: "歌詞がありません",
    .lyricsFetchButton: "LRCLIB から同期歌詞を取得",
    .lyricsNotFound: "LRCLIB でこの曲の歌詞が見つかりませんでした",
    .lyricsFetchFailed: "取得に失敗しました：%@",
    .sleepRemainingNotice: "約 %d 分後に一時停止します",
    .sleepAfterTrackNotice: "現在の曲の再生終了後に一時停止します",
    .sleepMinutesOption: "%d 分",
    .sleepAfterCurrentTrack: "現在の曲が終わったら停止",
    .sleepTurnOff: "スリープタイマーを解除",

    // Practice Deck
    .practiceBarsInteger: "%d小節",
    .practiceBarsSingular: "1小節",
    .practiceBarsDecimal: "%.1f小節",
    .practiceLoopNone: "A-B ループ未設定",
    .practiceLoopWaitingB: "A %@ · B 点を設定",
    .practiceLoopPassCount: " · %d回目",
    .practiceLoopSuspended: " · 一時停止",
    .practiceLoopModeOff: "オフ",
    .practiceLoopModeTrack: "1曲",
    .practiceLoopModeSection: "区間",
    .practiceLoopModeOffFull: "ループなし",
    .practiceLoopModeTrackFull: "1曲ループ",
    .practiceLoopModeSectionFull: "現在区間ループ",
    .practiceLoopSectionShort: "区間ループ",
    .practiceLoopTrackShort: "1曲ループ",
    .practiceSplitSectionShort: "分割",
    .practiceSplitSectionHere: "現在位置で分割",
    .practiceSplitDisabledHint: "先頭・末尾および既存区切りの近くには分割できません",
    .practiceSplitAddedBanner: "%@ で2区間に分割しました（%@）",
    .practiceSectionRenameAction: "区間名を変更",
    .practiceSectionRenamePlaceholder: "例：イントロ / Aメロ / サビ / ソロ",
    .practiceSectionPickToneAction: "この区間の音色を選択",
    .practiceSectionMergeDeleteAction: "統合して削除",
    .practiceRestartSectionAccessibility: "現在の区間の先頭へ（ダブルタップで曲頭）",
    .practiceWaveformAccessibility: "波形シークバー",
    .practiceDragMarkerAccessibility: "%@ マーカーをドラッグ",
    .practiceBookmarksChip: "区間しおり",
    .practiceSaveBookmarkTitle: "区間しおりを保存",
    .practiceSaveBookmarkSubtitle: "プリセットをタップしてすぐ保存",
    .practiceBookmarkCustomPlaceholder: "カスタム名",
    .practiceBookmarkRangeLoop: "現在の A-B を保存：%@ – %@",
    .practiceBookmarkRangePosition: "現在位置を保存：%@",
    .practiceBookmarkUpdateRange: "現在の A-B で範囲を更新",
    .practiceBookmarkRenameTitle: "区間しおり名を変更",
    .practiceBookmarkRenamePlaceholder: "しおり名",
    .practiceBookmarkRenameAction: "しおり名を変更",
    .practiceBookmarkDeleteAction: "しおりを削除",
    .bookmarkPresetIntro: "イントロ",
    .bookmarkPresetVerse: "Aメロ",
    .bookmarkPresetPreChorus: "Bメロ",
    .bookmarkPresetChorus: "サビ",
    .bookmarkPresetBridge: "ブリッジ",
    .bookmarkPresetSolo1: "ソロ 1",
    .bookmarkPresetSolo2: "ソロ 2",
    .bookmarkPresetOutro: "アウトロ",
    .practicePauseLoopAccessibility: "ループを一時停止",
    .practiceResumeLoopAccessibility: "ループを再開",
    .practiceClearAbAccessibility: "A-B をクリア",
    .practiceSetMarkerAccessibility: "%@ 点を設定",
    .practicePitchAccessibility: "移調",
    .practiceStemsAccessibility: "AI 5パート分離",
    .practiceCountInShort: "4拍",
    .practiceCountInAccessibility: "4拍カウントイン",
    .practiceKeepScreenOnAccessibility: "画面を常時点灯",
    .practiceVideoMirrorAccessibility: "動画を左右反転",
    .practiceSpeedDownAccessibility: "速度 -5%",
    .practiceSpeedResetAccessibility: "速度 %.2f 倍、タップで 1.00x にリセット",
    .practiceSpeedUpAccessibility: "速度 +5%",
    .practiceBpmAccessibility: "BPM %@",
    .practicePitchTitle: "移調（速度維持）",
    .practicePitchReadout: "%+d 半音 %+d セント",
    .practicePitchDown1: "-1 半音",
    .practicePitchUp1: "+1 半音",
    .practicePitchOriginal: "原曲キー (0 半音)",
    .practicePitchResetOriginal: "原曲キーに戻す",
    .practiceStemsTitle: "HTDemucs 5パート伴奏分離",
    .practiceStemsDownloading: "HTDemucs 6s モデルをダウンロード中… %d%%",
    .practiceStemsCheckingModel: "モデルを確認中…",
    .practiceStemsDecodingAudio: "音声をデコード中…",
    .practiceStemsRunningInference: "AI パート分離を実行中 (区間 %d/%d)…",
    .practiceStemsRetry: "AI 分離を再試行",
    .practiceStemsNeedModelTitle: "Meta HTDemucs 6s オフラインモデル (~105 MB) のダウンロードが必要です",
    .practiceStemsNeedModelBody:
      "初回のみダウンロードすれば、以降の分離は端末内でオフライン完結します。ボーカル・ギター・ベース・ドラム・その他の音量を個別に調整できます。",
    .practiceStemsDownloadAndSeparate: "ダウンロードして分離",
    .practiceStemsDownloadOnly: "モデルのみダウンロード",
    .practiceStemsModelReadyTitle: "HTDemucs 6s モデル準備完了",
    .practiceStemsModelReadyBody:
      "現在の曲をボーカル・ギター・ベース・ドラム・その他の5パートに分離します。結果は端末にキャッシュされ次回すぐ使えます。",
    .practiceStemsStart: "AI 5パート分離を開始",
    .stemVocals: "ボーカル",
    .stemGuitar: "ギター",
    .stemBass: "ベース",
    .stemDrums: "ドラム",
    .stemOther: "その他",
    .stemMuteAccessibility: "%@をミュート",
    .stemUnmuteAccessibility: "%@のミュートを解除",
    .stemSoloAccessibility: "%@をソロ",
    .stemUnsoloAccessibility: "%@のソロを解除",
    .practiceBpmUnknownHeader: "BPM 未検出 · タップまたは自動",
    .practiceBpmDownbeatSuffix: " · 1拍目 %@",
    .practiceBpmMinus1Accessibility: "BPM -1",
    .practiceBpmPlus1Accessibility: "BPM +1",
    .practiceBpmTap: "タップ",
    .practiceBpmTapValue: "タップ %.0f",
    .practiceBpmAuto: "自動",
    .practiceBpmBarSnap: "小節スナップ",
    .practiceBpmAlignDownbeat: "1拍目を合わせる",
    .practiceBpmAlignHint: "1拍目でタップすると波形の小節線が揃います",
    .practiceDownbeatLabel: "1拍目:",
    .practiceDownbeatMinus1Beat: "-1拍",
    .practiceDownbeatPlus1Beat: "+1拍",
    .practiceDownbeatHalfBar: "±2拍",

    // Settings, LAN Studio, Feedback, Metadata Editor & File Details
    .settingsTitle: "設定",
    .settingsLibrarySection: "ローカルライブラリとワイヤレス連携",
    .settingsWebStudioTitle: "LAN Web スタジオ",
    .settingsWebStudioSubtitle: "Wi-Fi 経由で曲のアップロード・タグ編集・練習マーカー設定",
    .settingsRunningBadge: "稼働中",
    .settingsRescanOnLaunch: "起動時に追加済みフォルダを差分更新",
    .settingsAutoDetectBpm: "バックグラウンドで BPM を自動検出",
    .settingsLibraryFooter: "ライブラリフォルダの追加・解除は「フォルダ」タブで行えます。",
    .settingsCacheSection: "ローカルキャッシュ",
    .settingsCacheTitle: "アートワーク・波形・ステムキャッシュを削除",
    .settingsCacheUsed: "使用量 %@",
    .settingsCacheCalculating: "計算中…",
    .settingsCacheClearButton: "削除",
    .settingsCacheConfirmTitle: "ローカルキャッシュを削除しますか？",
    .settingsCacheConfirmMessage: "メディアファイル本体は削除されません。アートワーク・波形・ステムは必要に応じて再生成されます。",
    .settingsCacheConfirmPreviewTitle: "アートワーク・波形・ステムキャッシュ",
    .settingsCacheConfirmSize: "現在の使用量 %@",
    .settingsCacheConfirmButton: "キャッシュを削除",
    .settingsAboutSection: "アプリ情報とフィードバック",
    .settingsVersion: "バージョン",
    .settingsExportDiagnostics: "診断ログをエクスポート",
    .settingsExportDiagnosticsSubtitle: "直近10分の音声・ギター・遅延計測ログを含む",
    .settingsSendFeedback: "Agent にフィードバックを送信",
    .studioEnableTitle: "Web スタジオを有効化",
    .studioRunningStatus: "LAN サーバー稼働中",
    .studioStoppedStatus: "停止中",
    .studioOpenInBrowser: "パソコンのブラウザで開く",
    .studioCopyLink: "リンクをコピー",
    .studioLinkCopiedBanner: "リンクをコピーしました",
    .studioHelpFooter:
      "同じ Wi-Fi 上のパソコンからドラッグ＆ドロップでアップロード、試聴、タグや練習マーカーの編集ができます。転送中は Play をフォアグラウンドに保ってください。",
    .studioSecuritySection: "セキュリティとポート",
    .studioPinPlaceholder: "アクセス PIN（任意）",
    .studioSavePin: "PIN を保存",
    .studioPinClearedBanner: "PIN を無効にしました",
    .studioPinSavedBanner: "PIN を保存しました",
    .studioPortLabel: "ポート",
    .studioApplyPort: "ポートを適用",
    .studioPortRangeError: "ポート番号は 1024〜65535 の範囲で指定してください",
    .studioActivityLog: "アクティビティログ",
    .studioStartError: "ポート %d で Web スタジオを起動できませんでした：%@",
    .studioStoppedError: "Web スタジオが停止しました：%@",
    .feedbackDefaultSummary: "利用フィードバック",
    .feedbackAttachmentSummary: "スクリーンショット付きフィードバック",
    .feedbackEmailHeader: "Agent フィードバック用メール",
    .feedbackEmailInvalid: "メールアドレスの形式が正しくありません",
    .feedbackEmailFooter: "フィードバック送信先としてこの端末内にのみ保存されます。",
    .feedbackSubjectHeader: "件名",
    .feedbackSubjectPlaceholder: "問題やご要望を一言で入力",
    .feedbackDetailsHeader: "詳細",
    .feedbackDetailsPlaceholder: "再現手順、期待する動作、実際の結果…",
    .feedbackAddImages: "画像を追加",
    .feedbackRemoveImageAccessibility: "画像を削除",
    .feedbackImagesFooter: "最大 6 枚のスクリーンショットをメールに添付できます。",
    .feedbackIncludeDiagnostics: "再生・ライブラリ診断情報を添付",
    .feedbackIncludeRecentLogs: "直近約10分間の診断ログを添付",
    .feedbackIncludeRecentLogsFooter:
      "ログはメモリ内にのみ保持され通常時はディスクに書き込まれません。パスワードやトークンは自動的にマスクされます。",
    .feedbackGmailShareHint:
      "送信先メールアドレスをコピーしました。共有シートで Gmail を選び、宛先に貼り付けて件名を確認してください。",
    .feedbackGmailPreShareNote:
      "標準メール未設定のため共有シートから送信します。送信時に送信先メールアドレスをコピーしますので、Gmail の宛先に貼り付けてください。",
    .feedbackNoMailApp:
      "メールアプリを開けませんでした。Gmail をインストールするか、標準メールを設定してください。",
    .feedbackSendButton: "送信",
    .feedbackSentBanner: "フィードバックを送信しました。ありがとうございます！",
    .feedbackSavedDraftBanner: "下書きとして保存しました",
    .feedbackSendFailedBanner: "送信に失敗しました。しばらくしてからお試しください",
    .feedbackMailOpenedCopied: "メールアプリを開きました（内容もコピー済み）",
    .feedbackMailOpenedWithImages: "メールアプリを開きました。画像は手動で添付してください（本文コピー済み）",
    .feedbackNoMailCopied: "メールアプリが見つかりません。内容をクリップボードにコピーしました",
    .feedbackCopiedOnly: "フィードバック内容をクリップボードにコピーしました",
    .metadataBackingSuffix: " (伴奏)",
    .metadataRestoreDefault: "元のタグに戻す",
    .metadataRestoredBanner: "「%@」の元のタグを復元しました",
    .metadataBatchTitle: "タグを一括編集（%d ファイル）",
    .metadataSingleTitle: "タグを編集",
    .metadataChooseCover: "アートワークを選択",
    .metadataRevertCover: "アートワーク変更を取り消す",
    .metadataBatchCoverHint: "選択したアートワークは全 %d ファイルに適用されます",
    .metadataFieldTitle: "タイトル",
    .metadataFieldArtist: "アーティスト",
    .metadataFieldAlbum: "アルバム",
    .metadataFieldAlbumArtist: "アルバムアーティスト",
    .metadataFieldYear: "年",
    .metadataFieldGenre: "ジャンル",
    .metadataFieldTrackNumber: "トラック番号",
    .metadataLockedTitle: "タイトル（一括編集中はロック）",
    .metadataLockedTrackNumber: "トラック番号（一括編集中はロック）",
    .metadataOnlineSearching: "オープン楽曲データベースを検索中…",
    .metadataOnlineMatchButton: "タグとアートワークを自動検索",
    .metadataKeepBackingToggle: "タイトルに「(伴奏)」接尾辞を保持",
    .metadataMatchesFound: "%d 件の候補が見つかりました（タップして入力後、右上の保存をタップ）",
    .metadataNoMatches: "一致する候補が見つかりませんでした。検索語を変えてお試しください。",
    .metadataOnlineHeader: "オンライン補完",
    .metadataOnlineFooter: "MusicBrainz・Cover Art Archive・iTunes をアカウントや API キー不要で利用します。",
    .metadataTagsHeader: "タグ",
    .metadataBatchFooter: "空でない項目のみ全ファイルに書き込まれます。タイトルとトラック番号は各曲の元の値を維持します。",
    .metadataFileHeader: "ファイル",
    .metadataFileName: "ファイル名",
    .metadataFolder: "フォルダ",
    .metadataDuration: "再生時間",
    .metadataSize: "サイズ",
    .metadataFileDetailsButton: "メディアファイル詳細",
    .metadataPlaceholderLocked: "（各曲の元の値を維持）",
    .metadataPlaceholderMixed: "（複数値が混在 — 空欄のまま維持）",
    .metadataImageReadError: "選択した画像を読み込めませんでした",
    .metadataImageInvalidError: "有効な画像ファイルではありません",
    .metadataSavedCoverFailedBanner: "タグを保存しましたが、アートワークの取得に失敗しました",
    .metadataSavedBanner: "「%@」を保存しました",
    .metadataCandidateSingle: "シングル",
    .metadataCandidateStaged: "入力済み · 上の保存をタップ",
    .fileDetailsTitle: "メディアファイル詳細",
    .fileDetailsSectionFile: "ファイル",
    .fileDetailsRelativePath: "相対パス",
    .fileDetailsFileSize: "ファイルサイズ",
    .fileDetailsModifiedAt: "更新日時",
    .fileDetailsSectionMedia: "メディア",
    .fileDetailsSectionAudio: "音声",
    .fileDetailsLoading: "読み込み中…",
    .fileDetailsFormat: "形式",
    .fileDetailsSampleRate: "サンプルレート",
    .fileDetailsBitDepth: "ビット深度",
    .fileDetailsBitrate: "ビットレート",
    .fileDetailsChannels: "チャンネル",
    .fileDetailsResolution: "解像度",
    .fileDetailsSectionPractice: "練習",
    .fileDetailsBpmUnset: "未検出",
    .fileDetailsMono: "モノラル",
    .fileDetailsStereo: "ステレオ",
    .fileDetailsChannelsCount: "%d チャンネル",

    // Stem Engine & Model Manager Errors
    .stemModelDownloadFailedFallback: "HTDemucs モデルをダウンロードできませんでした。ネットワーク接続を確認して再試行してください。",
    .stemModelHttpStatus: "サーバーから HTTP %d が返されました",
    .stemModelInvalidFile: "検証エラー：ダウンロードしたモデルが不完全または無効です (%lld KB)",
    .stemModelInstallFailed: "モデルのインストールに失敗しました：%@",
    .stemErrModelNotReady: "HTDemucs 6s モデルが未ダウンロードです。先にモデル (~105 MB) をダウンロードしてください。",
    .stemErrUnreadableAudio: "音声ファイルを開けません：%@",
    .stemErrDecodingFailed: "音声トラックをデコードできません：%@",
    .stemErrEmptyAudio: "分離可能な音声データがありません",
    .stemErrInferenceFailed: "HTDemucs パート分離の推論に失敗しました：%@",
    .stemErrWriteFailed: "ステムキャッシュを書き込めません：%@",
    .stemErrPcmIncomplete: "一時 PCM ファイルが不完全です",
    .stemErrCacheVerifyFailed: "ステムキャッシュの検証に失敗しました",
    .stemErrModelLoadFailed: "モデルの読み込みに失敗しました：%@",
    .stemErrUnsupportedAudioFormat: "非対応の音声形式です",
    .stemErrCreateConverterFailed: "オーディオコンバータを作成できません",
    .stemErrAllocBufferFailed: "音声バッファを確保できません",
    .stemErrCreatePcmFailed: "一時 PCM ファイルを作成できません",
    .stemErrConverterFailed: "音声変換エラー",

    // LAN Web Studio (HTML + JS)
    .webTitle: "Play · Web スタジオ",
    .webStatusConnecting: "接続中…",
    .webTabTracks: "トラック",
    .webTabPlaylists: "プレイリスト",
    .webTabPractice: "練習",
    .webForgetPinTitle: "保存した PIN を消去",
    .webDropLead: "音声または動画ファイルをここにドロップ",
    .webDropOr: "または",
    .webChooseFiles: "ファイルを選択…",
    .webSearchPlaceholder: "タイトル・アーティスト・アルバム・ジャンルを検索…",
    .webFilterAll: "すべて",
    .webFilterAudio: "音声",
    .webFilterVideo: "動画",
    .webColTitle: "タイトル",
    .webColAlbum: "アルバム",
    .webColTime: "時間",
    .webColAdded: "追加日",
    .webNewPlaylistPlaceholder: "新規プレイリスト",
    .webPracticePlaylistCheckbox: "練習リスト",
    .webSelectPlaylistEmpty: "プレイリストを選択または作成してください",
    .webFilterTracksPlaceholder: "トラックを絞り込み…",
    .webLoadInPlayer: "▶ プレーヤーに読み込む",
    .webPresetHeading: "練習プリセット",
    .webSpeedLabel: "速度",
    .webPitchLabel: "移調",
    .webLoopA: "ループ A",
    .webLoopB: "ループ B",
    .webSetA: "A に設定",
    .webSetB: "B に設定",
    .webLoopEnabled: "ループ有効",
    .webTargetRepeats: "目標リピート回数（0 = 無制限）",
    .webSavePreset: "プリセットを保存",
    .webBrowserPreviewNote: "ブラウザ試聴では速度と A/B ループが適用されます。",
    .webBookmarksHeading: "区間しおり",
    .webBookmarkPlaceholder: "ラベル（例：サビ）",
    .webAddAtAb: "現在の A/B で追加",
    .webAddAtPlayhead: "再生位置で追加",
    .webNothingPlaying: "再生中の項目なし",
    .webPinTitle: "スタジオ PIN を入力",
    .webPinSubtitle: "iPhone / iPad の Play › 設定 › LAN Web スタジオで確認できます。",
    .webPinUnlock: "ロック解除",
    .webPinWrong: "PIN が正しくありません。再試行してください",
    .webPinForgotten: "PIN を消去しました",
    .webEditMetadataTitle: "タグ情報を編集",
    .webFindOnline: "オンライン検索",
    .webResetToTags: "元のタグに戻す",
    .webAddToPlaylistTitle: "プレイリストに追加",
    .webStatusFormat: "{platform} · v{version} · {tracks} 曲 · {playlists} プレイリスト",
    .webItemsCount: "{n} 件",
    .webNoMatches: "一致する項目がありません",
    .webLibraryEmpty: "ライブラリが空です — 上のエリアにファイルをドロップしてください",
    .webChipEdited: "編集済み",
    .webChipVideo: "動画",
    .webChipPractice: "練習",
    .webChipMissing: "欠落",
    .webChipPreset: "プリセット",
    .webPreviewTitle: "試聴",
    .webUploadQueued: "待機中",
    .webUploadUnsupported: "非対応形式",
    .webUploadAdded: "追加済み",
    .webUploadSaved: "保存済み",
    .webUploadErrorPrefix: "エラー ",
    .webUploadNetworkError: "ネットワークエラー",
    .webMustBeNumber: "{field} は数値で入力してください",
    .webSavedToast: "保存しました",
    .webResetConfirm: "すべての変更を破棄し、ファイルの元のタグに戻しますか？",
    .webResetToast: "元のタグに戻しました",
    .webSearchingOnline: "MusicBrainz / iTunes を検索中…",
    .webNoCandidates: "候補が見つかりませんでした。",
    .webAppliedToast: "適用しました",
    .webNoPlaylistsYet: "プレイリストがまだありません。「プレイリスト」タブで作成してください。",
    .webAddedToPlaylistToast: "プレイリストに追加しました",
    .webNoPlaylistsShort: "プレイリストなし",
    .webPlaylistItemsSummary: "{n} 件 · {duration}",
    .webFindTrackPlaceholder: "追加するトラックを検索…",
    .webMoveUpTitle: "上へ移動",
    .webMoveDownTitle: "下へ移動",
    .webCopyPresetTitle: "曲のプリセットをこの項目にコピー",
    .webClearPresetTitle: "項目のプリセットをクリア",
    .webEmptyPlaylist: "プレイリストは空です",
    .webDeletePlaylistConfirm: "プレイリスト「{name}」を削除しますか？",
    .webNoSavedPresetToast: "この曲には保存済みプリセットがありません",
    .webPresetCopiedToast: "プリセットをコピーしました",
    .webChooseTrackPlaceholder: "— トラックを選択 —",
    .webLoopMarkerFormatError: "ループ時刻は m:ss.mmm 形式で入力してください",
    .webChooseTrackFirstError: "先にトラックを選択してください",
    .webLoadTrackFirstError: "先にこのトラックをプレーヤーに読み込んでください",
    .webPresetSavedToast: "プリセットを保存しました",
    .webPresetClearedToast: "プリセットを初期状態に戻しました",
    .webPresetResetToast: "プリセットをリセットしました",
    .webJumpTitle: "移動",
    .webUseAsLoopTitle: "A-B ループに設定",
    .webNoBookmarksYet: "区間しおりはまだありません",
    .webDefaultCueLabel: "区間",
    .webSetLoopAFirstError: "先にループ A 点を設定してください",
    .webOfflineStatus: "オフライン — Play がフォアグラウンドで Web スタジオが有効か確認してください",
    .webMissingTrack: "曲が見つかりません",
    .webErrLoopOrder: "B 点は A 点より後に設定してください",
    .webErrLoopTooShort: "ループ区間は 200 ミリ秒以上必要です",
    .webErrLoopNeedsAB: "ループを有効にするには A 点と B 点の両方が必要です",
    .webErrUnsupportedFileType: "非対応のファイル形式です .%@",
    .webErrTooManyFiles: "同名のファイルが多すぎます：%@",
    .webErrMetadataLookupUnavailable: "オンラインのメタデータ検索は現在利用できません",

    // Guitar Tone Studio (NAM + IR + TONE3000)
    .toneHeaderTitle: "アンプ",
    .toneLiveOn: "モニター中",
    .toneLiveOff: "ミュート",
    .toneNoInterfaceShort: "I/F 未接続",
    .toneFeedbackGuardTitle: "ハウリング防止ミュート",
    .toneFeedbackGuardMessage: "USB オーディオ I/F または有線ヘッドホンが未接続です。I/F を接続するか、下の DI ループ試聴をご利用ください。",
    .toneMicPermissionDenied: "オーディオ入力権限が必要です。iOS の設定で Play のマイクアクセスを許可してください。",
    .toneTunerTitle: "チューナー",
    .toneTunerMute: "ミュート",
    .toneTunerInTune: "チューニングOK",
    .toneTunerWaiting: "弦を弾いてください…",
    .tonePresetUnsaved: "未保存の変更あり",
    .tonePresetSavedHint: "保存済み・練習モードで選択可能",
    .tonePresetSaveAs: "新規プリセットとして保存",
    .tonePresetSaveAsPlaceholder: "例：J-Rock サビリード",
    .tonePresetRevert: "未保存の変更を元に戻す",
    .tonePresetRevertShort: "戻す",
    .tonePresetRevertedBanner: "プリセット「%@」を元に戻しました",
    .tonePresetResetFactory: "工場出荷時の値に戻す",
    .tonePresetDeleteConfirmTitle: "プリセット「%@」を削除しますか？",
    .tonePresetDeleteConfirmMsg: "カスタムプリセットのみ削除されます。ダウンロード済み NAM / IR は保持されます。",
    .tonePresetSavedBanner: "プリセット「%@」を保存しました",
    .tonePresetPickerTitle: "プリセットを選択",
    .tonePresetTabBuiltIn: "プリセット",
    .tonePresetTabCustom: "カスタム",
    .tonePresetBuiltInBadge: "プリセット",
    .tonePresetCustomBadge: "カスタム",
    .tonePresetBuiltInReadOnlyHint: "読取専用・調整後は「別名保存」でカスタム保存",
    .tonePresetBuiltInUnsaved: "調整済み・カスタムへ別名保存",
    .tonePresetSaveAsShort: "別名保存",
    .tonePresetPickerBuiltInNotice:
      "プリセットは保護されており編集・削除できません。右のコピーボタンでカスタム保存できます。",
    .tonePresetCustomEmptyTitle: "カスタムプリセットはまだありません",
    .tonePresetCustomEmptyHint:
      "プリセットを調整して「別名保存」するか、.playtone ファイルを読み込んで作成できます。",
    .tonePresetSaveCurrentAsCustom: "現在の音色をカスタム保存",
    .tonePresetActiveBadge: "使用中",
    .toneBlockGate: "ゲート",
    .toneBlockDrive: "歪み",
    .toneBlockNam: "NAM",
    .toneBlockCab: "IR",
    .toneBlockEq: "EQ",
    .toneBlockSpace: "空間",
    .toneGateTitle: "入力・ノイズゲート",
    .toneGateThreshold: "スレッショルド",
    .toneGateRelease: "リリース",
    .toneCalibrateLink: "I/F チャンネル＆dBu 校正",
    .toneDriveTitle: "ドライブ / ブースター（内蔵回路・ペダル NAM）",
    .toneDriveModeTS808: "TS808",
    .toneDriveModeBD2: "BD-2",
    .toneDriveModeRAT: "RAT",
    .toneDriveModeCleanBoost: "Boost",
    .toneDriveModePedalNam: "ペダル NAM",
    .toneDriveAmount: "ドライブ",
    .toneDriveTone: "トーン",
    .toneDriveLevel: "レベル",
    .tonePedalNamInput: "ペダル入力トリム",
    .tonePedalNamMix: "ペダルミックス (Mix)",
    .tonePedalNamTone: "ペダルトーン (Tone)",
    .toneGearStagesHeader: "チャンネル / ゲイン段切替",
    .toneFamilyStageCount: "%d 段階",
    .tonePickBuiltInPedal: "内蔵 / ローカルペダル",
    .toneNamTitle: "NAM ニューラルアンプ",
    .tonePickBuiltInAmp: "内蔵定番 / ローカルアンプ",
    .toneOpenTone3000: "TONE3000 で探す",
    .toneImportLocalFile: "ファイル読込",
    .toneInputTrim: "入力トリム",
    .toneOutputLevel: "出力レベル",
    .toneSlimQuality: "A2 精度ティア",
    .toneCabTitle: "ゼロ遅延 IR キャビネット",
    .toneCabFullRigHint: "Full Rig モデル（キャビ込）のため IR バイパスを推奨します。",
    .tonePickBuiltInIr: "内蔵定番 / ローカル IR",
    .toneCabHpf: "ローカット (HPF)",
    .toneCabLpf: "ハイカット (LPF)",
    .toneCabSteepLpf: "48 dB/oct 急峻 LPF",
    .toneCabLevel: "キャビレベル",
    .toneEqTitle: "4バンド EQ & ポストコンプ",
    .toneEqBass: "低域",
    .toneEqMid: "中域",
    .toneEqTreble: "高域",
    .toneEqPresence: "プレゼンス",
    .toneCompEnable: "ポスト光学コンプレッサー",
    .toneCompThreshold: "スレッショルド",
    .toneCompRatio: "レシオ",
    .toneSpaceTitle: "ステレオディレイ＆リバーブ",
    .toneDelayEnable: "ステレオディレイ",
    .toneDelayPingPong: "ピンポン",
    .toneDelaySyncBpm: "曲の BPM に同期",
    .toneDelayTime: "ディレイタイム",
    .toneDelayFeedback: "フィードバック",
    .toneDelayTone: "トーン",
    .toneDelayMix: "ディレイミックス",
    .toneReverbEnable: "プレートリバーブ",
    .toneReverbDecay: "ディケイ",
    .toneReverbDamping: "ダンピング",
    .toneReverbMix: "リバーブミックス",
    .toneAuditionTitle: "DI ループ試聴（手放し音作り）",
    .toneAuditionSubtitle: "内蔵または録音したドライ音をループしながら音色を調整",
    .toneAuditionStop: "停止",
    .toneAuditionJRock: "ロック",
    .toneAuditionLead: "リード",
    .toneAuditionBlues: "ブルース",
    .toneAuditionClean: "クリーン",
    .toneAuditionRecord: "DI録音",
    .toneAuditionStopRec: "録音停止",
    .toneAuditionPlayRec: "録音再生",
    .toneIoSheetTitle: "オーディオ I/F と校正",
    .toneIoRouteHeader: "現在のオーディオルート",
    .toneIoInterfacePresets: "I/F クイック校正",
    .toneIoChannelHeader: "楽器入力チャンネル",
    .toneIoBufferHeader: "バッファサイズ（小さいほど低遅延）",
    .toneIoDbuHeader: "I/F 0 dBFS 最大入力レベル",
    .toneIoCalibrateNamToggle: ".nam の input_level_dbu に自動校正",
    .toneIoSpeakerOverride: "内蔵スピーカー出力を許可（ハウリング注意）",
    .toneAssetPickerAmpTitle: "NAM アンプを選択",
    .toneAssetPickerPedalTitle: "ペダル NAM を選択",
    .toneAssetPickerIrTitle: "キャビネット IR (.wav) を選択",
    .toneAssetSectionBuiltIn: "内蔵定番パック（解説付き）",
    .toneAssetSectionCustom: "TONE3000 キャッシュ＆インポート",
    .tone3000Title: "TONE3000 ライブラリ",
    .tone3000Connected: "OAuth 2.0 PKCE 接続済み",
    .tone3000SetupTitle: "TONE3000 アカウントを連携",
    .tone3000SetupSubtitle:
      "tone3000.com › Settings › API Keys で Publishable Key (t3k_pub_...) を作成し、Redirect URI に miniplayer://oauth/tone3000 を登録してください。",
    .tone3000KeyPlaceholder: "t3k_pub_... Publishable Key を貼付",
    .tone3000CopyRedirect: "Redirect URI をコピー",
    .tone3000SignIn: "TONE3000 にログイン",
    .tone3000SignOut: "ログアウト",
    .tone3000WebPicker: "Web で選択",
    .tone3000SearchPlaceholder: "アンプ・ペダル・IR を検索…",
    .tone3000FeedTrending: "人気",
    .tone3000FeedLatest: "新着",
    .tone3000FeedFavorites: "お気に入り",
    .tone3000FeedDownloaded: "取得済み",
    .tone3000LoadVariant: "読込",
    .tone3000Downloading: "モデルをダウンロード中…",
    .tone3000QuickSearchHeader: "ぼっち・John Mayer おすすめ検索",
    .tone3000DownloadPack: "一括取得 (%d 段階)",
    .tone3000DownloadingPackProgress: "ダウンロード中 %d/%d…",
    .tone3000PackLoadedBanner: "「%@」(%d 段階) を一括読込しました",
    .tonePracticeGuitarOn: "ギター",
    .tonePracticeGuitarOff: "ギターOFF",
    .tonePracticePanelTitle: "ギター音色プリセット",
    .tonePracticeOpenStudio: "アンプタブで調整",
    .tonePracticeGuitarLevel: "ライブギター音量",
    .tonePracticeBackingLevel: "伴奏トラック音量",
    .tonePracticeBindTrack: "この曲のデフォルト音色として記憶",
    .tonePracticeBoundBanner: "「%@」をこの曲のデフォルト音色に設定しました",
    .tonePracticeUnboundBanner: "この曲のデフォルト音色設定を解除しました",
    .tonePresetExportCurrent: "現在のプリセットを書出 (.playtone.json)",
    .tonePresetExportAll: "全プリセットを書出 (.playtone.json)",
    .tonePresetImportFile: "プリセット / アレンジを読込",
    .tonePresetImportedBanner: "%d 件の音色プリセットを読み込みました",
    .toneArrangementTitle: "楽曲セクション自動切替",
    .toneArrangementAutoSwitch: "自動切替",
    .toneArrangementAddSection: "現在の区間を追加",
    .toneArrangementSectionPlaceholder: "例：イントロ / ソロ / サビ",
    .toneArrangementEmptyHint: "再生位置で区切りを追加して曲を複数区間に分割し、区間ループや滑らかな音色自動切替が行えます",
    .toneArrangementExport: "書出",
    .toneArrangementImport: "読込",
    .toneArrangementImportedBanner: "%d 件の楽曲アレンジを読み込みました",
    .toneArrangementAddedBanner: "区間「%@」→ %@ を追加しました",
    .toneArrangementDeleteSection: "区間を削除",
    .toneRouteWiredShort: "有線",
    .toneFilterAll: "すべて",
    .toneFilterAmp: "アンプ",
    .toneFilterFullRig: "フルリグ",
    .toneFilterPedal: "ペダル",
    .toneFilterIR: "IR",
    .toneErrFileTooLarge: "ファイルサイズが 64 MB 上限を超えています",
    .toneErrUnsupportedToneFile: "未対応のファイル形式です（.nam または .wav を選択）",
    .toneErrUnsupportedSchema: "未対応のプリセット / アレンジ形式です",
  ]
}

# MiniPlayer — 系统架构与模块契约规范 (Architecture & Module Contracts)

> **版本**：v1.1.0 (`versionCode = 10100`, 应用显示名 `Play`, `applicationId = "com.miniplayer.app"`, `minSdk = 26`, `targetSdk = 35`)  
> **配套产品设计文档**：[DESIGN.md](./DESIGN.md)  
> **构建与离线环境**：Kotlin `2.0.21` · AGP `8.7.1` · Android NDK `27.0.12077973` + CMake `3.22.1` (`libminiplayer_amp.so`, C++20, `c++_static`, `arm64-v8a` + `armeabi-v7a`) · Jetpack Compose BOM `2024.10.01` (Material 3 `1.3.1`) · AndroidX Media3 `1.5.1` · Microsoft ONNX Runtime Android `1.20.0` · SQLite (`SQLiteOpenHelper` `DATABASE_VERSION = 6` + Kotlin `StateFlow`)

---

## 1. 模块分层与并行开发边界 (Module Ownership & Worktree Isolation)

为支持多模块零冲突并行开发，代码库按严格包边界切分为 **共享契约层 (`main` 基座)**、**核心数据与元数据层 (`feat/core`)** 与 **Media3 播放引擎及 Compose M3 界面层 (`feat/ui-player`)**：

```mermaid
flowchart TD
    subgraph UI_Player["feat/ui-player (@coder-ui)"]
        UI["com.miniplayer.app.ui.*\nM3 Screens · GuitarIcon · PracticeDeck · VideoPracticeSurface\nMetadataEditorSheet · SettingsScreen"]
        VM["MiniPlayerViewModel"]
        PL["com.miniplayer.app.player.* & player.beat.*\nPlaybackService · RealTimeSonicAudioProcessor · HtdemucsStft\nStemSeparationEngine · PlayerController · PracticeLoopEngine\nCountInMetronome · WaveformExtractor · BpmDetector\nBeatGridAnalyzer · TonalFrontEnd · DpBeatTracker · TempoRegression\nBeatSyncFeatures · DownbeatViterbi · AttackAligner · StemBlockReader"]
    end

    subgraph LAN_Studio["feat/lan-studio (@coder-lan)"]
        LAN["com.miniplayer.app.lan.*\nLanStudioServer (:8088 HTTP/1.1 + 206 Range)\nQrCodeGenerator · LanStudioSheet · Web SPA"]
    end

    subgraph Shared["main 基座共享契约 (禁止破坏已有签名)"]
        Models["com.miniplayer.app.core.model.*\nModels.kt (不可变领域模型与枚举)"]
        Contracts["com.miniplayer.app.core.*\nCoreContracts.kt & CoreRegistry"]
    end

    subgraph Core_Impl["feat/core (@coder-core)"]
        Impl["DefaultMiniPlayerCore"]
        DB["core.db.*\nMiniPlayerDatabase (SQLite 10 表)\nMediaRepository (响应式 Flow)"]
        Scan["core.scanner.*\nSafFolderScanner (游标增量扫描 + 防重 + 离线保护)"]
        Meta["core.metadata.*\nAudioTagCodec · SmartFilenameParser · ArtistSplitter\nOnlineMetadataCompleter · LrcParser · M3uPlaylistCodec"]
        Upd["core.update.*\nAppUpdater · ApkValidator"]
    end

    UI --> VM
    UI -. "💻 入口呼出" .-> LAN
    LAN --> Contracts
    VM --> PL
    VM --> Contracts
    PL --> Contracts
    Contracts -. "CoreRegistry 绑定" .-> Impl
    Impl --> DB
    Impl --> Scan
    Impl --> Meta
    Impl --> Upd
```

### 1.1 工作树目录与文件独占归属规则（零合并冲突保证）

| 角色 / 分支 | 隔离工作树路径 | 独占新增/修改范围 | 严禁触碰的文件（防止合并冲突） |
|---|---|---|---|
| **基座 (`main`)** | `/usr/local/google/home/chii/Developer/miniplayer` | Gradle 构建脚本、`AndroidManifest.xml`、`res/` 基础资源、`core/model/Models.kt`、`core/CoreContracts.kt` | — |
| **`@coder-core` (`feat/core`)** | `.worktrees/coder-core` | `core/DefaultMiniPlayerCore.kt`、`core/db/**`、`core/scanner/**`、`core/metadata/**`、`core/update/**`、`app/src/test/java/com/miniplayer/app/core/**` | **严禁修改** `MainActivity.kt`、`MiniPlayerApplication.kt`、`player/**`、`ui/**`、`lan/**`、`AndroidManifest.xml`、`build.gradle.kts` |
| **`@coder-ui` (`feat/ui-player`)** | `.worktrees/coder-ui` | `MainActivity.kt`、`MiniPlayerApplication.kt`、`player/**`、`ui/**`（预留 `💻` 顶栏按钮与设置入口回调） | **严禁修改** `core/db/**`、`core/scanner/**`、`core/metadata/**`、`core/update/**`、`lan/**`、`build.gradle.kts` |
| **`@coder-lan` (`feat/lan-studio`)** | `.worktrees/coder-lan` | `lan/LanStudioServer.kt`、`lan/QrCodeGenerator.kt`、`lan/LanStudioSheet.kt` 及 `lan/**` 内部辅助类、`app/src/test/java/com/miniplayer/app/lan/**` | **严禁修改** `core/**`、`player/**`、`ui/**`、`MainActivity.kt`、`build.gradle.kts` |
| **`@tester` (`feat/verify`)** | `.worktrees/tester` | 合并 `feat/core` + `feat/ui-player` + `feat/lan-studio`、挂接 `LanStudioSheet`、集成测试 `app/src/test/**`、`README.md`、`TEST_REPORT.md`、Release 打包与 GitHub 发布 | — |

> **关键离线构建约束**：本地 Gradle 离线缓存已预置 `media3-exoplayer:1.5.1`、`media3-session:1.5.1`、`media3-common:1.5.1`、`media3-extractor:1.5.1`、`media3-datasource:1.5.1`、`media3-decoder:1.5.1`、`media3-container:1.5.1`（已全部配入 `app/build.gradle.kts`）。**注意本地离线缓存不含 `media3-ui`**：视频渲染统一使用 Jetpack Compose `AndroidView(factory = { TextureView(it) })` 配合 `exoPlayer.setVideoTextureView(textureView)`，天然完美支持 `1.0x–4.0x` 缩放平移变换与 `scaleX = -1f` 水平镜像翻转！

---

## 2. SQLite 数据库完整 DDL 规范 (`core/db/MiniPlayerDatabase.kt`)

采用原生高性能 `SQLiteOpenHelper`（开启 `WAL` 并发读写模式与 `PRAGMA foreign_keys = ON`）配合协程 `Dispatchers.IO` 与 `MutableStateFlow` 失效通知机制（避免离线环境 KSP 注解处理器依赖问题）：

```sql
-- 1. 受控 SAF 根目录表
CREATE TABLE saf_roots (
    root_id INTEGER PRIMARY KEY AUTOINCREMENT,
    tree_uri TEXT NOT NULL UNIQUE,
    tree_doc_id TEXT NOT NULL,           -- 用于父子目录重叠检测 (如 primary:Music vs primary:Music/Lossless)
    display_name TEXT NOT NULL,
    is_writable INTEGER NOT NULL DEFAULT 0,
    mount_state TEXT NOT NULL DEFAULT 'MOUNTED', -- MOUNTED | OFFLINE_UNMOUNTED | PERMISSION_REVOKED
    last_scan_at INTEGER NOT NULL DEFAULT 0
);

-- 2. 任意层级文件夹规则表 (DATABASE_VERSION = 2; 支持根或任意子文件夹标记练习文件夹与「不自动归类」，并通过 onUpgrade/onOpen 安全幂等迁移列)
CREATE TABLE folder_rules (
    folder_uri TEXT PRIMARY KEY,
    root_id INTEGER NOT NULL REFERENCES saf_roots(root_id) ON DELETE CASCADE,
    rel_path TEXT NOT NULL,              -- 相对根目录路径，如 "" (根) 或 "Backing/J-Rock"
    is_practice_folder INTEGER NOT NULL DEFAULT 0,
    exclude_from_grouping INTEGER NOT NULL DEFAULT 0, -- 1 表示该目录及继承子目录不参与专辑/歌手/视频自动归类
    respect_nomedia INTEGER              -- 历史兼容保留列；扫描器始终忽略 .nomedia 完整索引媒体
);
CREATE INDEX idx_folder_rules_root_path ON folder_rules(root_id, rel_path);

-- 3. 音视频媒体主表
CREATE TABLE media_items (
    item_id INTEGER PRIMARY KEY AUTOINCREMENT,
    document_uri TEXT NOT NULL UNIQUE,
    root_id INTEGER NOT NULL REFERENCES saf_roots(root_id) ON DELETE CASCADE,
    parent_rel_path TEXT NOT NULL DEFAULT '',
    file_name TEXT NOT NULL,
    mime_type TEXT NOT NULL,
    is_video INTEGER NOT NULL DEFAULT 0,
    size_bytes INTEGER NOT NULL DEFAULT 0,
    last_modified INTEGER NOT NULL DEFAULT 0,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    width INTEGER NOT NULL DEFAULT 0,
    height INTEGER NOT NULL DEFAULT 0,
    raw_title TEXT,
    raw_artist TEXT,
    raw_album TEXT,
    raw_album_artist TEXT,
    raw_track_num INTEGER,
    raw_year INTEGER,
    parsed_title TEXT NOT NULL,          -- SmartFilenameParser 预清洗标题
    parsed_artist TEXT,                  -- SmartFilenameParser 路径/文件名推断歌手
    parsed_album TEXT,                   -- SmartFilenameParser 路径推断专辑
    is_backing_track INTEGER NOT NULL DEFAULT 0,
    embedded_cover_path TEXT,            -- 缓存的内嵌封面或视频关键帧缩略图路径
    folder_cover_uri TEXT,               -- 同目录 cover.jpg / folder.jpg URI
    fingerprint_key TEXT NOT NULL,       -- "${file_name.lowercase()}|${size_bytes}|${duration_ms}" 用于移动后迁移书签
    last_position_ms INTEGER NOT NULL DEFAULT 0,
    last_played_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX idx_media_root_parent ON media_items(root_id, parent_rel_path);
CREATE INDEX idx_media_fingerprint ON media_items(fingerprint_key);
CREATE INDEX idx_media_is_video ON media_items(is_video);

-- 4. 第 1 层本地元数据覆盖表 (<5ms 瞬时生效，非破坏性)
CREATE TABLE media_metadata_overrides (
    item_id INTEGER PRIMARY KEY REFERENCES media_items(item_id) ON DELETE CASCADE,
    title TEXT,
    artist TEXT,
    album TEXT,
    album_artist TEXT,
    track_num INTEGER,
    year INTEGER,
    cover_local_path TEXT,
    updated_at INTEGER NOT NULL,
    synced_to_file INTEGER NOT NULL DEFAULT 0
);

-- 5. 多歌手拆分交叉索引表
CREATE TABLE media_item_artists (
    item_id INTEGER NOT NULL REFERENCES media_items(item_id) ON DELETE CASCADE,
    artist_norm TEXT NOT NULL,
    artist_display TEXT NOT NULL,
    ord INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (item_id, artist_norm)
);
CREATE INDEX idx_artist_norm ON media_item_artists(artist_norm);

-- 6. 播放列表与明细表 (支持普通列表与 🎯 练习列表，支持音视频混排)
CREATE TABLE playlists (
    playlist_id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    is_practice_playlist INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);

CREATE TABLE playlist_items (
    playlist_id INTEGER NOT NULL REFERENCES playlists(playlist_id) ON DELETE CASCADE,
    item_id INTEGER NOT NULL REFERENCES media_items(item_id) ON DELETE CASCADE,
    sort_order INTEGER NOT NULL,
    added_at INTEGER NOT NULL,
    PRIMARY KEY (playlist_id, item_id)
);
CREATE INDEX idx_playlist_sort ON playlist_items(playlist_id, sort_order);

-- 7. 单曲练习状态记忆表 (DATABASE_VERSION = 5; onUpgrade/onOpen 经 ensurePracticeStateV5Columns 幂等迁移新增列，旧行默认 beat_grid_source = 0 AUTO_LEGACY 保留原值不批量清空)
CREATE TABLE track_practice_states (
    item_id INTEGER PRIMARY KEY REFERENCES media_items(item_id) ON DELETE CASCADE,
    practice_speed REAL NOT NULL DEFAULT 1.0,
    pitch_semitones INTEGER NOT NULL DEFAULT 0,
    pitch_cents INTEGER NOT NULL DEFAULT 0,
    preserve_formants INTEGER NOT NULL DEFAULT 1, -- v1.0.9 遗留兼容列 (v1.0.10 起改为纯粹时域 Sonic 升降调，不再启用 STFT 共振峰处理)
    bpm INTEGER NOT NULL DEFAULT 120,             -- 整数兼容列 (= round(bpm_precise))
    bpm_precise REAL,                             -- v1.0.13 双精度拍速 (30.0..300.0, NULL 读取为 bpm.toDouble())
    count_in_mode TEXT NOT NULL DEFAULT 'OFF',    -- OFF | BEAT_4 (读取旧库 SEC_1/SEC_2 自动映射为 BEAT_4)
    pre_roll_enabled INTEGER NOT NULL DEFAULT 0,
    loop_enabled INTEGER NOT NULL DEFAULT 0,
    bar_snap_enabled INTEGER NOT NULL DEFAULT 1,  -- 1 开启 A-B 循环与标尺小节边界自动吸附
    first_downbeat_ms INTEGER NOT NULL DEFAULT 0, -- 非折叠第 1 小节重拍锚点 (ms, 允许 < 0 向前外推前奏小节)
    beats_per_bar INTEGER NOT NULL DEFAULT 4,     -- v1.0.13 每小节拍数 (4 或 3)
    phrase_offset_bars INTEGER NOT NULL DEFAULT 0,-- v1.0.13 4 小节乐句起点相对锚点的小节偏移
    beat_grid_source INTEGER NOT NULL DEFAULT 0,  -- v1.0.13 网格来源: 0=AUTO_LEGACY, 1=AUTO_MIX, 2=AUTO_STEMS, 3=EMBEDDED_TAG, 4=MANUAL
    stem_mix TEXT NOT NULL DEFAULT '',            -- 5 轨混音紧凑编码 (vocals,guitar,bass,drums,other|muted|solo)
    active_a_ms INTEGER,
    active_b_ms INTEGER,
    video_mirror INTEGER NOT NULL DEFAULT 0,
    video_zoom REAL NOT NULL DEFAULT 1.0,
    hud_dock_top INTEGER NOT NULL DEFAULT 0,
    video_seek_mode TEXT NOT NULL DEFAULT 'AUTO', -- AUTO | EXACT
    updated_at INTEGER NOT NULL
);

-- 8. 命名段落书签表 (Intro / Verse / Chorus / Solo 1 等)
CREATE TABLE practice_bookmarks (
    bookmark_id INTEGER PRIMARY KEY AUTOINCREMENT,
    item_id INTEGER NOT NULL REFERENCES media_items(item_id) ON DELETE CASCADE,
    label TEXT NOT NULL,
    a_ms INTEGER NOT NULL,
    b_ms INTEGER NOT NULL,
    saved_speed REAL,
    created_at INTEGER NOT NULL
);
CREATE INDEX idx_bookmarks_item_a ON practice_bookmarks(item_id, a_ms);

-- 9. 歌词缓存表 (内嵌 / 同目录 .lrc / LRCLIB 联网)
CREATE TABLE lyrics_cache (
    item_id INTEGER PRIMARY KEY REFERENCES media_items(item_id) ON DELETE CASCADE,
    synced_lrc TEXT,
    plain_lyrics TEXT,
    source TEXT NOT NULL,                -- EMBEDDED | LOCAL_LRC | LRCLIB
    source_modified_at INTEGER NOT NULL DEFAULT 0
);

-- 10. 极简全局偏好键值表
CREATE TABLE app_settings (
    pref_key TEXT PRIMARY KEY,
    pref_value TEXT NOT NULL
);
```

---

## 3. 共享契约与动态服务注册 (`Models.kt` & `CoreContracts.kt`)

为保证 `@coder-core` 与 `@coder-ui` 在各自独立工作树内**无需等待对方即可直接编译通过并运行测试**：
1. `core/model/Models.kt` 完整定义了所有不可变模型与纯函数辅助工具（包含半音/音分转 `PlaybackParameters.pitch` 的精确数学工具 `PracticeMath.computePitchFactor(semitones, cents)`、节拍间隔计算 `PracticeMath.computeClickIntervalMs(bpm, speed)`、`tnum` 时间格式化等）。
2. `core/CoreContracts.kt` 定义了四大核心接口与总门面 `MiniPlayerCoreProvider`：
   - `MediaLibraryContract`：响应式 `StateFlow` 观察文件夹树/平铺、专辑聚合（含 `未知专辑`）、歌手聚合、视频列表、播放列表（含 `🎯 练习列表`）、书签聚合、单曲练习状态与全局设置，以及增删改方法。
   - `FolderScannerContract`：添加 SAF 根目录（返回 `AddRootResult`：成功 / 已包含在父目录 / 已自动合并旧子目录）、增量重扫全部或单个根目录、移除根目录、切换任意目录/子目录 `练习文件夹` 与 `不自动归类 (exclude_from_grouping)` 规则（扫描始终忽略 `.nomedia`）。
   - `MetadataEngineContract`：保存单曲或批量 `MetadataDraft`（第 1 层数据库覆盖 + 可选第 2 层 SAF 原子写回）、恢复原始标签、单曲免 Key 联网候选检索（`searchOnlineCandidates`）、文件夹/`未知专辑`批量匹配预览（`previewBatchCompletion`）与批量提交、获取同步 `.lrc` 歌词、`.m3u/.m3u8` 导入导出。
   - `AppUpdateContract`：检查 GitHub Releases 最新版本、带进度与 SHA-256 + 签名校验下载 APK、触发 `FileProvider` 安装 Intent。
3. **`CoreRegistry.get(context)` 零冲突解耦绑定**：
   - `@coder-core` 在 `feat/core` 分支实现 `com.miniplayer.app.core.DefaultMiniPlayerCore(context: Context) : MiniPlayerCoreProvider`。
   - `CoreRegistry` 通过反射优先加载 `DefaultMiniPlayerCore(context)`；当 `@coder-ui` 在隔离分支单独编译调试时自动回退至内置内存态 `InMemoryPreviewCore`，合入 `feat/verify` 后自动零改动激活真实引擎！

---

## 4. `feat/core` 关键工程实现契约 (`@coder-core`)

1. **有效元数据计算 (`COALESCE` 链)**：
   - `effectiveTitle = override.title?.takeIf { it.isNotBlank() } ?: rawTitle?.takeIf { it.isNotBlank() } ?: parsedTitle`
   - `effectiveArtist = override.artist?.takeIf { it.isNotBlank() } ?: rawArtist?.takeIf { it.isNotBlank() } ?: parsedArtist ?: "未知歌手"`
   - `effectiveAlbum = override.album?.takeIf { it.isNotBlank() } ?: rawAlbum?.takeIf { it.isNotBlank() } ?: parsedAlbum`（若为空或空白，归入 `AlbumSummary.UNKNOWN_ALBUM_KEY`，标题显示 `"未知专辑"`，`isUnknownAlbum = true`）。
   - 每次写入/清除 `media_metadata_overrides` 或新文件入库时，同步通过 `ArtistSplitter.split(effectiveArtist, effectiveAlbumArtist)` 重建该曲目的 `media_item_artists` 行，并发出响应式刷新信号。
2. **子目录 `folder_rules` 最近祖先继承算法**：
   - 判断某文件 `(root_id, parent_rel_path)` 是否属于 `练习文件夹` (`isPracticeFolder`) 或 `不自动归类` (`isExcludedFromAutoGrouping`) 时，沿路径前缀向上匹配 `folder_rules`（例如 `"Backing/J-Rock"` 依次匹配 `"Backing/J-Rock"` → `"Backing"` → `""`），命中最近一条显式规则即采用其对应字段值；子目录切换单项开关时自动继承并保留另一项有效属性。
3. **SAF 扫描离线保护与防重 (`SafFolderScanner.kt`)**：
   - 先校验 `contentResolver.persistedUriPermissions` 是否包含该 `treeUri`（缺失则标为 `PERMISSION_REVOKED`）；再尝试查询根文档游标（若抛出异常或返回 `null`/不可读则标为 `OFFLINE_UNMOUNTED`），**严禁删除该 `root_id` 下的任何 `media_items` 或书签**。
   - 仅在 `mount_state == MOUNTED` 且游标完整遍历成功时，对消失的 URI 先尝试 `fingerprint_key` 迁移绑定，确系删除的文件再清理记录。
   - **重命名文件夹去重 (`v1.0.5`)**：子目录改名（含仅大小写改名 `rock` → `Rock`，及完整改名 `rock` → `metal`）后，文件夹视图只保留新目录，绝不同时出现 `Rock` 与 `rock`：
     - `SafFolderScanner.performSingleRootScan`：增量命中（`documentUri` 相同、`sizeBytes`/`lastModified > 0` 相同）时，仅当 `parentRelPath` 与 `fileName` 也一致才视为零变更；否则发出 `MovedMediaUpdate` 原地迁移 `parent_rel_path`/`file_name`。若 SAF 改变了子文档 URI，则在未见旧条目中按 `(fileName 忽略大小写, sizeBytes, lastModified > 0)` 唯一匹配并迁移，保留 `itemId`、播放列表、书签、覆盖层与已提取元数据，无需重新调用 `MediaMetadataRetriever`。
     - `SafOverlapDetector` 同卷 `subPath` 忽略大小写比较；`AlreadyAdded` 时同步更新根目录 `treeUri`/`treeDocId`/`displayName` 并全量重扫，`AlreadyCoveredByParent` 时先全量重扫父根；`SafVolumeProbe.Mounted.liveDisplayName` 用于同步根目录自身改名。
     - `reconcileRootScan`（`SqliteMediaStoreBackend` 与 `InMemoryMediaStoreBackend`）：按实时 `scannedFolders` 规范化仅大小写不同的 `media_items.parent_rel_path`，并将 `folder_rules` 迁移到改名后的路径（含嵌套前缀 `rock/classic` → `Rock/classic`）或删除已消失目录的陈旧规则。
     - `MediaRepository.browseFolder`：子目录**只**来自实时 `scanned_folders` 与 `media_items`（`folder_rules` 不再合成幽灵目录），按小写去重并优先采用 `scanned_folders` 的大小写；面包屑旧路径 `rock` 自动解析为 `Rock`；`rulesMap` 查找支持忽略大小写回退。
     - `MediaRepository.snapshotVersion: StateFlow<Long>` 在每次 `refreshNow()` 后递增，`MiniPlayerViewModel` 据此刷新当前文件夹下钻；`MainActivity` 在非首次 `ON_START` 调用防抖（`1500 ms`、扫描中跳过）的 `onAppForegrounded()` 后台增量重扫，外部文件管理器改名后切回即自动更新。
4. **二进制音频标签安全编解码 (`AudioTagCodec.kt`)**：
   - 支持纯 JVM 解析与重写：`.mp3` (**ID3v2.3 / ID3v2.4** `TIT2/TPE1/TALB/TPE2/TRCK/TDRC/APIC`)、`.flac` (**FLAC Metadata Blocks** `VORBIS_COMMENT` type=4 + `PICTURE` type=6)、`.ogg/.opus` (Vorbis Comment packet)、`.m4a/.mp4` (`moov.udta.meta.ilst` `©nam/©ART/©alb/aART/trkn/©day/covr`)。
   - **MP4 偏移修正铁律**：当 `moov` 原子位于 `mdat` 音频载荷之前且改写 `ilst` 导致 `moov` 字节长度变化 $\Delta$ 时，必须遍历所有 `trak.mdia.minf.stbl` 下的 `stco`（32位偏移 +$\Delta$；若溢出则升级）与 `co64`（64位偏移 +$\Delta$）同步修正偏移表！
   - **SAF 落盘铁律**：先在 `cacheDir/tag_stage/<itemId>.tmp` 生成完整新文件并二次读取校验头部合法性，再通过 `contentResolver.openFileDescriptor(docUri, "rw")` 覆写并调用 `Os.ftruncate(pfd.fileDescriptor, tmpFile.length())` + `Os.fsync(pfd.fileDescriptor)`。
5. **免 Key 自动联网补全 (`OnlineMetadataCompleter.kt`)**：
   - **候选暂存、手动保存 (`v1.0.5`)**：`MetadataDraft` 新增 `coverRemoteUrl`、`syncedLrc`、`plainLyrics`。`DefaultMetadataEngine.saveMetadata` 在进入 `fileWriteMutex.withLock` **之前**解析封面字节（本地 `coverBytes` 优先，否则 `onlineCompleter.downloadCoverBytes(coverRemoteUrl)`；下载失败时保留原覆盖封面），锁内写入覆盖封面与 `TagWriteSpec`，并在单曲保存时以 `LyricsSource.LRCLIB` upsert `LyricsCacheRow`。`MiniPlayerViewModel.saveMetadataDraft` 保存成功后刷新播放队列元数据、`_currentCoverBytes` 与 `_currentLyrics`，再关闭编辑器。
   - `MusicBrainzClient`：携带 `User-Agent: MiniPlayer/1.0.0 (https://github.com/codescv/miniplayer)`，内置 `Mutex + lastRequestMs` 实现 `1000 ms` 最小请求间隔。
   - **CAA `3.0s` 超时竞速回退**：查询封面时对 `coverartarchive.org/release/{mbid}/front-500` 设置 `connectTimeout = 3000, readTimeout = 3000`；若超时或非 `200`，立即采用并发/备选 `ItunesSearchClient` 返回的 `1000x1000bb.jpg` URL。

---

## 5. `feat/ui-player` 关键工程实现契约 (`@coder-ui`)

1. **`PlaybackService.kt` (`MediaSessionService`) & `RealTimeSonicAudioProcessor.kt` (`v1.0.2`)**：
   - Manifest 声明 `android:foregroundServiceType="mediaPlayback"` 与 `androidx.media3.session.MediaSessionService` Intent Filter。
   - `ExoPlayer.Builder(this)` 配置 `AudioAttributes` (`USAGE_MEDIA`, `AUDIO_CONTENT_TYPE_MUSIC`)、`handleAudioFocus = true`、**`setHandleAudioBecomingNoisy(true)`**。
   - **纯粹时域 Sonic 零寻址变调与端侧 `HTDemucs` (`htdemucs_6s`) 离线五轨混音管线 (`RealTimeSonicAudioProcessor` + `StemSeparationEngine` + `HtdemucsStft`, `v1.0.10`)**：
     1. **纯粹时域 `SonicAudioProcessor` 实时变调**：移除 STFT 共振峰保护开关与相位/包络修饰路径；`DefaultAudioSink` 注入常驻激活（`isActive() == true`）的 `RealTimeSonicAudioProcessor`，连续点击半音/音分微调时在 `queueInput` 内将旧 `Sonic` 残余采样排空拼接至直接内存 `stagingBuffer` 并原地切换参数，在 `(1.0x, 0st, unity stems)` 下严格逐比特零延迟透传。
     2. **Meta `htdemucs_6s` (`htdemucs_6s.onnx`) 端侧离线五轨分离与线性 `BFP10` 内存映射时域混音**：`StemModelManager` 管理 `filesDir/models/htdemucs_6s.onnx`（首次使用按需从 GitHub Release `v1.0.10` 流式下载 `~105 MB` ONNX 模型并校验 `> 20 MB` 及 ModelProto 头，绝不静默回退假模型）；`StemSeparationEngine` 解码音频并重采样至 `44,100 Hz` 立体声，以 `7.8 s`（`343,980` 采样，`overlap = 0.25`，三角过渡权重）滑窗经 `HtdemucsStft`（`4096`-pt 周期 Hann `cac=True` 实数谱）与 ONNX Runtime（`OrtSession`）分离出 `[VOCALS, GUITAR, BASS, DRUMS, OTHER(other+piano)]` 五轨立体声，流式编码至 `cacheDir/stems/htdemucs_<id>_<mtime>.stems`（`64` 帧线性块浮点 `BFP10`，每块 `820` 字节，`FORMAT_VERSION = 2`，`SNR ≈ 61 dB`，`MappedByteBuffer` `O(1)` 随机访问）。播放时 `RealTimeSonicAudioProcessor` 在 `flush()` 后的首帧利用两阶段归一化互相关在 `playheadMs` 邻域实现 **0 采样级对齐**，在时域完成五轨独立增益/静音/独奏混音与软限幅后直通 `SonicAudioProcessor`。
   - 视频熄屏续播：当 Activity 进入后台/熄屏时仅调用 `exoPlayer.clearVideoTextureView(surface)` 而不调用 `pause()`，使视频音轨在后台零中断继续播放；Activity 回到前台时重新绑定 `TextureView`。
2. **`PracticeLoopEngine.kt`、`WaveformLoopRuler`、`BeatGrid` v2 & `com.miniplayer.app.player.beat.*` (`v1.0.2` / `v1.0.9` / `v1.0.13`)**：
   - 所有 `ExoPlayer` API 调用严格运行在主线程 (`exoPlayer.applicationLooper`)。
   - A-B 循环边界通过 `exoPlayer.createMessage { _, _ -> handleLoopWrap() }.setLooper(exoPlayer.applicationLooper).setPosition(bMs).setDeleteAfterDelivery(false).send()` 注册；任何修改 `aMs`/`bMs`、挂起循环、切换曲目或手动 `seekTo` 前必须先执行 `activeMessage?.cancel()`。
   - **1:1 浮点手柄拖拽、非折叠小节刻度与乐句高亮 (`WaveformLoopRuler` + `BeatGrid` v2)**：`.pointerInput(safeDuration)` 严格仅以 `safeDuration` 为 Key；`BeatGrid` 以双精度浮点 `bpmPrecise: Double`（`beatDurationMs = 60_000.0 / bpmPrecise`）、非折叠锚点 `firstDownbeatMs: Long`（绝不执行 `% barDuration` 取模折叠，允许负值）、`beatsPerBar`（`4` 或 `3`）及 `phraseOffsetBars` 计算全曲小节边界，4 小节乐句长刻度严格按 `grid.isPhraseStart(grid.barIndexAt(tMs))` 对齐；`BpmQuickBar` 提供 `小节对齐`、`对齐第1拍`（自动吸附最近已检测拍点并置 `MANUAL`）、一键 `自动` 重检，以及 `DownbeatFixRow`（`-1拍`、`+1拍`、半小节模糊高亮 `±2拍`、`-10ms`、`+10ms`）与分轨升级提示胶囊。
   - **BeatGrid v2 六阶节拍与重拍对齐引擎 (`BeatGridAnalyzer` + `WaveformExtractor.loadOrDetectBeatGrid`, `v1.0.13`)**：
     1. **分轨快速通道与缓存策略**：优先检查 `cacheDir/waveforms/bpm_v4_<id>_<mtime>.dat`（若缓存为 `AUTO_MIX`/`AUTO_LEGACY` 而更新的 `.stems` 分轨文件已存在则判定缓存过期）；若存在 `StemSeparatedTrackCache`（`.stems`），直接由 `StemBlockReader`（经 `decodeBlockMono` 跳过 `VOCALS` 批量解码 `64` 帧 `BFP10` 块）从 `DRUMS` 提瞬态、`BASS` 提低音 PCP、`0.4·BASS + GUITAR + OTHER` 提色度，省去 `MediaCodec` 解码并输出 `AUTO_STEMS`；否则解码前 `45 s` PCM（律动晚于 `15 s` 进入时自动扩展至 `60 s`），严格裁剪解码器负 PTS 静音样本并解析 MP3 LAME/Xing 24-bit 延迟/填充信息。
     2. **Stage 1–3（前端、连续拍速先验、Ellis DP 与稳健回归）**：`BpmDetector` + `BeatFeatureFrames` 在单趟采样循环内同步累积 `100 Hz` 四频带通量（`Low < 155 Hz`、`Mid 155–2400 Hz`、`High > 2400 Hz` 及 `> 6 kHz` 双二阶高通空气频带）与 `400 Hz` 宽带+中高频瞬态上升沿信号；`TonalFrontEnd` 通过输出率多相抗混叠抽取器（`÷4` 47 抽头截止 `0.85/4`、`÷16` 15 抽头）驱动 `RealFft`（打包实数基 2 FFT：`2048`-pt 色度/Tonnetz STFT 与 `1024`-pt `2.69 Hz/bin` Bass PCP STFT，配 ±12 半音池化对数中值白化）；`DpBeatTracker` 以 Stage 2 双精度 `exactBpm` 为先验执行 Ellis 动态规划（`α = 30`，跳距 `[0.7τ0, 1.4τ0]`，维护累积拍号 `n_m` 并在 `400 Hz` 边沿上做抛物线精修）；`TempoRegression` 对 `(n_m, t_m)` 执行 Theil–Sen 初值 + Huber IRLS 稳健回归（`2.5 * 1.4826 * MAD` 内点门限）求 `< 0.01 BPM` 精度周期 `T` 与相位 `φ`，`> 90 s` 曲目额外解码 `42%` 处 `20 s` 中段窗口，仅在采样精确容器且 `|ΔT|·span/T² < 0.25` 时启用整拍数锁相，否则采用逆方差斜率融合（MP3 永不跨窗锁相以规避 VBR 寻址 PTS 偏差）。
     3. **Stage 4–6（拍同步特征、重拍 Viterbi 与起振前沿回溯）**：`BeatSyncFeatures` 在均匀回归网格上选用完全落入拍体 `[t_m+118, t_{m+1}-103] ms` 的无瞬态污染色度帧（`> 190 BPM` 或变速自由拍自动回退双帧线性插值），计算 `K, S, A, H1, Bj, Cad, Sec, Fill, Crash, Step, Click`（均经带下界 `max(1.4826·MAD, p90-p50, floor)` 稳健标准化）、连续鼓存在度 `drumPresence` 及 4 折叠和声节奏周期 `harmRhythm ∈ {1, 2, 4}`；`DownbeatViterbi` 在 `(PRE | GROOVE) × 16`（及 `3/4` `× 12`）状态图上对 P-A（常规 `2 & 4` 军鼓）与 P-B（半拍第 3 拍军鼓）采用零均值 L2 归一化模板解码，`GROOVE` 内小节相位严格确定性推进（仅保留 `(r,3) -> (0,0)` `-3.5` 乐句重置），经前向-后向最大边缘似然求 `downbeatMargin`、`phraseMargin` 与结构半小节翻转裕度 `halfBarAmbiguous`，并执行逐小节符号翻转后验检查 `meterIrregular`；`AttackAligner` 在所有强拍的 `400 Hz` 正向差分信号上按 `0.12 · d_peak` 向前回溯起振点，取加权中位数 `attackOffsetMs` 并预留 `-2 ms` 余量输出 `firstDownbeatMs`。
     4. **原子状态流转与串行持久化**：`PracticeLoopEngine.applyAutoDetectedBeatGrid` 原子写入 `(bpmPrecise, bpm, firstDownbeatMs, beatsPerBar, phraseOffsetBars, beatGridSource)`，严格保护 `MANUAL` 不被自动覆盖；`StemSeparationEngine` 生成 `.stems` 后按 `decideStemsRegrid` 执行静默升级（`|Δanchor| < T/4 ∧ |Δbpm| < 0.3`）、低置信度自动重吸附或 `PendingStemsGridChip` 非阻塞询问；`MiniPlayerViewModel` 通过 `SerializedPracticeStateWriter` 按 `itemId` 串行合并落盘，彻底杜绝并发协程乱序写回旧状态。
   - **一键 `关 ↔ 4拍` 纯节拍预备拍 (`CountInMode` & `CountInMetronome`, `v1.0.9` / `v1.0.13`)**：`PracticeLoopEngine.cycleCountInMode()` 直接在 `OFF` 与 `BEAT_4` 间一键切换，木鱼拍距由 `CountInMetronome.computePreciseClickIntervalMs(exactBpm, speed)` 按双精度拍速精确计算。
   - 视频连续循环（`countInMode == OFF`）：记录 `seekStartRealtimeMs` 至 `Player.Listener.onRenderedFirstFrame`（或 `onPlaybackStateChanged(STATE_READY)`）耗时；若 `> 80 ms` 且 `videoSeekMode == AUTO`，自动将 `exoPlayer.setSeekParameters(SeekParameters(1_500_000L, 0L))` 应用于后续循环绕回。
3. **练习模式确定性状态机与专属视觉标识 (`MiniPlayerViewModel.kt` & `GuitarIcon.kt`)**：
   - 全应用（日常播放页、练习顶栏、横屏视频 HUD、曲库/列表菜单）统一采用自绘矢量吉他图标 **`GuitarIcon`** 标识练习模式，屏幕常亮采用纯图标切换按钮（`DeckIconToggleButton` + `Icons.Outlined.LightMode`）。
   - 点播入口携带 `PlayContext` 枚举：`PRACTICE_PLAYLIST` | `PRACTICE_FOLDER` | `BOOKMARK_JUMP(bookmarkId)` | `CASUAL`。
   - 前三者立即置 `isPracticeModeActive = true`、展开 `PracticeDeck` 并应用 `PracticeState`（倍速 + 半音/音分 + BPM + A/B 区间）；`CASUAL` 置 `isPracticeModeActive = false`、播放参数保持 `(1.0f, 1.0f)`。
4. **自适应启动图标圆形蒙版光学居中 (`res/drawable/ic_launcher_foreground.xml`, `v1.0.6`)**：
   - 针对 Android `AdaptiveIconDrawable` 将 `108×108dp` 画布裁剪为内圈 `72×72dp`（`cx = 54, cy = 54, r = 36dp`，光学安全区 `r = 22dp..24dp`）的圆形桌面遮罩，`ic_launcher_foreground.xml` 将「版型 A」宽肩 351 拨片与居中圆角播放三角按 **`0.60x`（`38.4dp × 37.8dp`）** 缩放并光学居中于 `x ∈ [34.8, 73.2]`、`y ∈ [36.5, 74.3]`（左右肩半径 `19.6dp`、底尖半径 `20.3dp`，四周留出 `~15dp–16dp` 均匀边距）。
5. **`evenOdd` 主题图标镂空与（已被 `v1.0.8` 取代的）系统毛玻璃深色图标底板 (`res/drawable/ic_launcher_monochrome.xml`, `res/mipmap-anydpi-v26/ic_launcher.xml`, `v1.0.7`)**：
   - （`v1.0.7` 历史方案，`v1.0.8` 已恢复 `values-night` 并自绘深色底板，见第 6 条）**删除 `res/values-night/colors.xml`**，`color/ic_launcher_background` 仅保留默认限定符且固定为纯白 `#FFFFFF`（与 Google Maps 相同），`ic_launcher_pick = #F97316`、`ic_launcher_play = #FFFFFF`。ColorOS 15 / OxygenOS 15「暗色图标」桌面检测到明亮/彩色的 `<background>` 时会用系统半透明磨砂毛玻璃深色底板替换之（Google Maps / Discord 行为）；若 APK 自带 `(night)` 限定的预压暗实色背景，桌面会跳过替换直接绘制实心深色圆。`aapt2 dump resources` 中 `color/ic_launcher_background` 必须只出现 `()` 一项，不得出现 `(night)`。
   - `<monochrome>` 指向独立的 `drawable/ic_launcher_monochrome.xml`：单条 `android:fillType="evenOdd"`（编译后 `fillType = 1`）复合路径，先描 `0.60x` 拨片外轮廓，再描内部播放三角轮廓。Android 13+ (`API 33`) 主题图标引擎对整个 drawable 统一着色（`Themed Icons` / Material You），双路径叠加会被染成实心拨片，偶奇填充保证三角区域被镂空透出底板。`ic_launcher_foreground.xml` 保持双 `<path>` 双色绘制不变。
6. **自绘磨砂炭灰深色图标底板 (`res/values/colors.xml`, `res/values-night/colors.xml`, `res/drawable/ic_launcher_background.xml`, `v1.0.8`)**：
   - OnePlus 13T（ColorOS 15）真机验证：桌面「暗色图标」自动转换仅对 Google Maps / Discord 等白名单 Play 商店包名生效，自定义 `applicationId = "com.miniplayer.app"` 不会被替换，故 `v1.0.7` 删除 `values-night` 后深色模式下仍显示浅色 `#FFFFFF` 底板。`v1.0.8` **恢复 `res/values-night/colors.xml`**，由资源限定符 `(night)` 自动切换深色底板。
   - `drawable/ic_launcher_background.xml`（`108×108dp`，`xmlns:aapt="http://schemas.android.com/aapt"`）由两条全画布 `<path android:pathData="M0,0h108v108h-108z">` 叠加而成，`android:fillColor` 均通过 `<aapt:attr>` 内联 `<gradient>`：第一层 `type="linear"` 纵向渐变（`startX = 54`、`startY = 16`、`endX = 54`、`endY = 92`，覆盖可见 `[18, 90]` 圆区），色标 `@color/ic_launcher_bg_top` `0.0` / `@color/ic_launcher_bg_mid` `0.48` / `@color/ic_launcher_bg_bottom` `1.0`；第二层 `type="radial"` 毛玻璃漫射高光（`centerX = 48`、`centerY = 32`、`gradientRadius = 46`），色标 `@color/ic_launcher_bg_glow_start` `0.0` / `@color/ic_launcher_bg_glow_mid` `0.55` / `#00FFFFFF` `1.0`。`mipmap-anydpi-v26/ic_launcher.xml` 的 `<background android:drawable="@drawable/ic_launcher_background" />` 与 `ic_launcher_round.xml` 保持不变。
   - 色值契约（`values/colors.xml` 浅色 `1D`）：`ic_launcher_background #F8FAFC`、`ic_launcher_bg_top #FFFFFF`、`ic_launcher_bg_mid #F8FAFC`、`ic_launcher_bg_bottom #F1F5F9`、`ic_launcher_bg_glow_start #00FFFFFF`、`ic_launcher_bg_glow_mid #00FFFFFF`、`ic_launcher_pick #F97316`、`ic_launcher_play #FFFFFF`；（`values-night/colors.xml` 深色磨砂炭灰）：`ic_launcher_background #282A30`、`ic_launcher_bg_top #363940`、`ic_launcher_bg_mid #282A30`、`ic_launcher_bg_bottom #1E2025`、`ic_launcher_bg_glow_start #1AFFFFFF`、`ic_launcher_bg_glow_mid #09FFFFFF`、`ic_launcher_pick #FB923C`、`ic_launcher_play #FFFBEB`。`aapt2 dump resources` 中上述 8 个 `color/` 条目均须同时存在 `()` 与 `(night)` 两个配置。
7. **深色主题抬升表面与动态色板上抬 (`ui/theme/Theme.kt`, `v1.0.7`)**：
   - `DefaultDarkScheme`（Android 8.0–11 或禁用动态取色时）采用 Google Material「Charcoal Dark」炭灰阶梯：`background` / `surface = #1E1F24`、`surfaceContainerLowest = #181A1F`、`surfaceContainerLow = #26282F`、`surfaceContainer = #2B2E36`、`surfaceContainerHigh = #32353E`、`surfaceContainerHighest = #3B3E48`。
   - Android 12+ (`API 31+`) 深色动态取色路径：`MiniPlayerTheme` 以 `elevateDynamicDarkSurfaces(dynamicDarkColorScheme(context))` 代替裸 `dynamicDarkColorScheme`，通过 `ColorScheme.copy` 将 Material You 深色色板整体上抬一个色调台阶：`background` / `surface ← surfaceContainer`、`surfaceContainerLowest ← surface`、`surfaceContainerLow ← surfaceContainerHigh`、`surfaceContainer ← surfaceContainerHighest`、`surfaceContainerHigh ← surfaceBright`；`surfaceContainerHighest` 与所有 `on*` 文字色保持原值，故 WCAG AA 对比度不受影响。`rememberAnimatedColorScheme` 的播放页封面取色色板不经过此函数。
8. **双 Tab 顶部标签与 `HorizontalPager` 双向零闪烁同步 (`ui/SubTabSync.kt`, `ui/SwipeableSubTabs.kt`, `ui/LibraryScreen.kt`, `ui/PlaylistsScreen.kt`, `v1.0.17`)**：
   - 纯 JVM 状态机 `SubTabPagerSync`（单调递增 `generation` + `pendingTarget`）与 `SubTabPagerController` 直接读取 `StateFlow<T>.value` 真相源：点击非当前 `FilterChip` 立即更新 `ViewModel` 选中态并启动单协程 `animateScrollToPage(target)`（动画途中锁住 `displayedPage = pendingTarget.page` 杜绝跨多页点击如 `文件夹 -> 视频` 的中间 Chip 闪烁，连续快速点击通过递增 `generation` 安全覆盖前序动画）；用户跟手滑动结束（`isScrollInProgress == false`）时按 `settledPage` 回写 `ViewModel`（若动画中途被手指打断拖拽或半滑松手回弹，同样在静止帧收敛并清除挂起目标，彻底避免 `Chip <-> Pager` 乒乓循环）。
   - `SubTabChipRow` 基于 `coords.positionInParent().x` 与 `chipRevealScrollTarget` 在窄屏横向滚动条中自动平滑滚入当前选中 Chip；`LibraryScreen`（4 页：`FOLDERS / ALBUMS / ARTISTS / VIDEOS`）与 `PlaylistsScreen`（3 页：`ALL / PRACTICE_ONLY / WITH_BOOKMARKS`，每页按各自 `pageFilter` 独立经 `playlistsForPage` 渲染真实目标列表）均将 `rememberSubTabPager` 与各页 `LazyListState` / `LazyGridState` 提升至全屏详情页（`AlbumDetailContent` / `ArtistDetailContent` / `PlaylistDetailContent`）早退分支之上，保证切页与进出详情页全程保留滚动位置，同时限定 `BackHandler` 与 FAB 可见性严格绑定当前展示的二级标签页。

---

## 6. 应用内 GitHub 自动更新安全规范 (`core/update/`)

1. **接口与配置**：读取 `BuildConfig.UPDATE_API_BASE`（默认 `"https://api.github.com/repos/codescv/miniplayer"`）：
   - `latestUrl = "${BuildConfig.UPDATE_API_BASE}/releases/latest"`
   - `listUrl = "${BuildConfig.UPDATE_API_BASE}/releases?per_page=5"`
2. **网络与重定向防护 (`AppUpdater.kt`)**：
   - 默认强制 `https://`（仅单元测试注入 `allowInsecureLoopback = true` 时允许 `http://127.0.0.1` / `localhost`）。
   - 关闭 `HttpURLConnection.instanceFollowRedirects`，手动处理 `301/302/303/307/308`，最多 **5 跳**，严禁 `HTTPS -> HTTP` 协议降级；JSON 响应上限 `2 MiB`。
   - 若 Release Assets 中存在 `SHA256SUMS.txt`，自动拉取并比对所选 `.apk` 文件的 SHA-256 摘要（不匹配立即删除 `.tmp` 并抛出 `CORRUPT_DOWNLOAD`）。
3. **APK 安装包四重校验 (`ApkValidator.kt`)**：
   - ① ZIP 魔数 `PK\x03\x04` 且内含 `AndroidManifest.xml`；
   - ② `PackageManager.getPackageArchiveInfo` 解析出的 `packageName == context.packageName` (`com.miniplayer.app`)；
   - ③ 新包 `longVersionCode > currentVersionCode`（严防版本降级攻击）；
   - ④ 签名证书集合与当前已安装宿主应用签名证书完全一致。
4. **一键下载并直接安装 (`DirectInstallCoordinator.kt`, `MiniPlayerViewModel.kt`, `v1.0.16`)**：落盘至 `context.cacheDir/updates/MiniPlayer-<tag>.apk`，下载与四重安全校验通过后无需二次确认点击，立即通过 `DirectInstallCoordinator` 状态机与 `FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", apkFile)` 拉起 `Intent.ACTION_VIEW` 系统安装器；若 `canRequestPackageInstalls()` 为 `false`，则记录待安装 APK 并跳转 `Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES`，当用户授权返回前台（`ON_START` / `onAppForegrounded` 或重建后的 Activity 首帧 `resumePendingInstallIfPermitted`）时自动续接拉起安装（同时在 `UiUpdateState.ReadyToInstall` 保留 `立即安装更新` 兜底按钮以防用户手动取消系统安装弹窗）。

---

## 7. 内置 PC 局域网 Web 管理台协议规范 (`com.miniplayer.app.lan.*`, `@coder-lan`)

1. **核心组件**：
   - `QrCodeGenerator.kt`：零第三方依赖的纯 Kotlin ISO/IEC 18004 二维码矩阵生成器，在手机端渲染 `http://<lan-ip>:8088` 扫码图。
   - `LanStudioServer.kt`：基于纯 JVM `ServerSocket` + 协程线程池实现的轻量 HTTP/1.1 服务（默认端口 `8088`，单元测试支持传 `0` 绑定随机空闲端口），直接桥接 `MiniPlayerCoreProvider`。
   - `LanStudioSheet.kt`：Jetpack Compose M3 模态面板，展示服务运行状态、局域网 IP 地址、二维码画布、一键复制地址、请求计数与启停开关。
2. **网络访问控制与安全边界**：
   - **私有局域网 IP 防火墙**：`accept()` 后立即校验对端 `InetAddress`，仅放行回环与局域网私网段（`127.0.0.0/8` / `::1`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、链路本地 `169.254.0.0/16` / `fe80::/10`），一切公网 IP 连接立即返回 `403 Forbidden` 并断开。
   - 支持可选会话 PIN / Bearer Token 校验与上传文件名路径穿越清洗（剥离 `..`、`/`、`\` 与控制字符）。
3. **REST API 与 HTTP `206` 媒体流端点规范**：
   - `GET /`：返回单页内联响应式 M3 风格 **PC Web Studio SPA**（纯原生 HTML5/CSS3/ES2022，支持深浅色自适应）。
   - **目录与无线上传**：
     - `GET /api/roots` · `GET /api/folders?rootId=&relPath=`：列出 SAF 根目录与子目录内容。
     - `POST /api/upload?rootId=&relPath=&fileName=`：流式接收二进制或 `multipart/form-data` 上传文件写入目标 SAF 目录（或测试目录），写入完成后自动调用 `scanner.rescanRoot(rootId, incremental = true)` 即刻入库。
     - `POST /api/folders/mkdir` · `POST /api/folders/rule`：新建子文件夹、一键切换子文件夹 `🎯 设为练习文件夹` (`isPracticeFolder`)。
   - **曲库表格与免 Key 联网补全**：
     - `GET /api/items?view=all|albums|artists|videos&q=`：返回曲库列表与有效标签、练习摘要。
     - `POST /api/metadata/update` · `POST /api/metadata/batch-update`：单曲或批量（遵循 `dirtyFields` 保护单曲标题/音轨号）保存标签。
     - `POST /api/metadata/auto-match?itemId=` · `POST /api/metadata/batch-auto-complete`：调用 `MetadataEngineContract` 执行免 Key 联网候选检索与批量自动补全。
     - `GET /api/metadata/candidates?itemId=`（及 `POST /api/metadata/auto-match` 的 `"candidatesOnly": true`，`v1.0.5`）：仅返回候选列表（`title`/`artist`/`album`/`albumArtist`/`trackNumber`/`year`/`coverUrl`/`syncedLrc`/`plainLyrics`/`confidence`/`source`），**不自动保存**；Web 编辑弹窗在 `#ed-candidates-box` 内点选候选仅填入表单并暂存 `coverRemoteUrl`/`syncedLrc`/`plainLyrics`，直到点击「保存更改」才经 `POST /api/metadata/update` 提交（服务端在 `coverRemoteUrl` 非空时自动加入 `MetadataField.COVER` 脏字段）。
   - **播放列表与 `🎯 练习列表` 编排**：
     - `GET /api/playlists` · `POST /api/playlists` · `PUT /api/playlists/{id}` · `DELETE /api/playlists/{id}`：增删改播放列表、切换 `isPracticePlaylist`、调整曲序。
     - `POST /api/playlists/import` · `GET /api/playlists/export?id=`：`.m3u8` 导入导出。
   - **PC 在线预听与键盘 `[` / `]` 段落书签工作台**：
     - `GET /api/stream?itemId=`：支持标准 **HTTP `206 Partial Content`**（解析 `Range: bytes=start-end` 请求头，返回 `Content-Range: bytes start-end/total` 与 `Accept-Ranges: bytes`），使 PC 浏览器 `<audio>` / `<video>` 元素可毫秒级任意拖拽进度条！
     - `GET /api/practice?itemId=` · `POST /api/practice/state` · `POST /api/practice/bookmark` · `DELETE /api/practice/bookmark?id=`：读写单曲 `PracticeState`（倍速、半音、音分、整数 `bpm` 与双精度 `bpmPrecise`、非折叠 `firstDownbeatMs`、`beatsPerBar`、`phraseOffsetBars`、`beatGridSource`；未改动拍速时前端不回传整数截断值，显式编辑拍速自动置 `MANUAL`）与命名 `PracticeBookmark`（PC 端支持快捷键 `Space` 播停、`[` 设 A、`]` 设 B 一键存书签，手机端打开即用）。

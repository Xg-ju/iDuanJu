import Compression
import Foundation
import UIKit

/// Full-fidelity local backup & smart-merge restore (`.idjbackup`).
///
/// Why this exists:
/// - When iOS sideload users switch signing certificates (or a certificate gets revoked) or move to a new device,
///   iOS `installd` forbids overwriting an app signed with a different `TeamIdentifier`.
/// - `AppBackup` packages all installed plugins (JS sources, hashes, extra domains, non-secret settings),
///   subscriptions, MacCMS sites, TVBox repos, watch history, favorites, source gates/order, Legado book sources,
///   novel shelf + progress, manga favorites + progress, and Telegram channel lists into one compact `.idjbackup` file.
/// - Alongside `UIFileSharingEnabled = true`, `writeAutoBackupIfNeeded()` keeps `Documents/AutoBackup/latest.idjbackup`
///   up to date so users can still copy their backup out from Apple's built-in "Files" app even after a certificate revoke.
enum AppBackup {
    static let fileExtension = "idjbackup"
    static let magicString = "idjbackup-v1"
    private static let binaryHeader = Data([0x49, 0x44, 0x4A, 0x42, 0x01]) // "IDJB" + v1

    struct Archive: Codable {
        var magic: String = AppBackup.magicString
        var version: Int = 1
        var createdAt: Date = Date()
        var appVersion: String
        var defaultsPlistBase64: String?
        var pluginsIndexBase64: String?
        /// `<safePluginDir>` -> `<fileName>` -> base64 bytes
        var pluginFiles: [String: [String: String]] = [:]
        /// Relative path under `Application Support/tvbox/` -> base64 bytes
        var tvboxFiles: [String: String] = [:]
        var legadoSourcesBase64: String?
        /// Relative path under `Documents/Novels/` -> base64 bytes
        var novelFiles: [String: String] = [:]
        /// Cross-platform iOS <-> Android smart-merge payload (optional for backward compatibility).
        var portable: PortableData? = nil
        /// Android-only prefs blob (preserved untouched if present).
        var androidPrefsBase64: String? = nil
    }

    /// Peer-platform native blobs carried over during cross-platform WebDAV two-way sync so iOS and Android
    /// never wipe each other's native snapshots when taking turns uploading `sync.idjbackup`.
    struct RemoteCarryover: Sendable {
        var androidPrefsBase64: String? = nil
        var extraNovelFiles: [String: String] = [:]
    }

    nonisolated static func extractCarryover(from rawData: Data) -> RemoteCarryover? {
        guard let archive = try? decodeArchive(rawData) else { return nil }
        return RemoteCarryover(
            androidPrefsBase64: archive.androidPrefsBase64,
            extraNovelFiles: archive.novelFiles
        )
    }

    struct PortableData: Codable {
        struct Progress: Codable {
            var sid: String
            var title: String
            var cover: String
            var epIndex: Int
            var ep: Int
            var sec: Double
            var dur: Double
            var updatedAtMs: Int64
            var epTitle: String? = nil
            var epGroup: String? = nil
        }
        struct Favorite: Codable {
            var sid: String
            var title: String
            var cover: String
            var updatedAtMs: Int64
        }
        struct CMSSiteItem: Codable {
            var key: String
            var name: String
            var api: String
            var adult: Bool? = nil
            var enabled: Bool? = nil
            var origin: String? = nil
        }
        struct PluginSubItem: Codable {
            var url: String
            var name: String? = nil
        }
        struct PluginBundleItem: Codable {
            var id: String
            var enabled: Bool? = nil
            var origin: String? = nil
            var bundleText: String
            var storageJson: String? = nil
            var settings: [String: String]? = nil
            var extraDomains: [String]? = nil
            var cookies: [PortableCookie]? = nil
        }
        struct PluginAccountItem: Codable {
            var id: String? = nil
            var nickname: String
            var avatarURL: String? = nil
            var subtitle: String? = nil
        }
        struct HomeFolderItem: Codable {
            var id: String
            var name: String
            var icon: String? = nil
            var sourceKeys: [String]
            var lastActiveKey: String? = nil
            var locked: Bool? = nil
        }
        struct HomePrefs: Codable {
            var homeOrder: [String]? = nil
            var homeHidden: [String]? = nil
            var homeFolders: [HomeFolderItem]? = nil
            var homeAliases: [String: String]? = nil
            var bottomTabOrder: [String]? = nil
            var bottomTabLabels: [String: String]? = nil
            /// 底栏显隐唯一真相源（收敛批7）；旧备份没有此字段，靠 showNovel/MusicTab 派生。
            var bottomTabHidden: [String]? = nil
            var pinnedSearchSources: [String]? = nil
            var showChannelsTab: Bool? = nil
            var showMangaTab: Bool? = nil
            var showNovelTab: Bool? = nil
            var showMusicTab: Bool? = nil
            var showTVBoxTab: Bool? = nil
            var enableCMS: Bool? = nil
            var adultChannels: Bool? = nil
            var adultManga: Bool? = nil
        }
        struct TGChannelItem: Codable {
            var username: String
            var title: String? = nil
            var isAdult: Bool? = nil
        }
        struct MangaProgressItem: Codable {
            var item: MangaItem
            var chapterId: String
            var chapterTitle: String
            var chapterIndex: Int? = nil
            var page: Int
            var pages: Int
            var updatedAtMs: Int64
            var chapterCount: Int? = nil
        }
        struct NovelChapterItem: Codable {
            var title: String
            var url: String
        }
        struct NovelBookItem: Codable {
            var key: String
            var id: String? = nil
            var title: String
            var author: String? = nil
            var coverURL: String? = nil
            var format: String? = nil
            var sourceURL: String? = nil
            var bookURL: String? = nil
            var tocURL: String? = nil
            var addedAtMs: Int64
            var chapters: [NovelChapterItem]? = nil
        }
        struct NovelProgressItem: Codable {
            var key: String
            var chapter: Int
            var offset: Int
            var chapterTitle: String? = nil
            var readTimeSec: Double? = nil
            var updatedAtMs: Int64
        }
        struct PortableCookie: Codable {
            var name: String
            var value: String
            var domain: String
            var path: String
            var secure: Bool
            var expiresMs: Int64? = nil
        }
        struct LegadoSourceAuthItem: Codable {
            var loginInfo: String? = nil
            var loginHeader: String? = nil
            var webLogin: String? = nil
            var updatedAtMs: Int64? = nil
            var loggedOutAtMs: Int64? = nil
        }
        struct LegadoAuthData: Codable {
            var states: [String: LegadoSourceAuthItem]? = nil
            var cookies: [PortableCookie]? = nil
        }
        struct MusicTrackItem: Codable {
            var id: String
            var source: String
            var sourceTrackId: String
            var title: String
            var artist: String
            var album: String
            var coverURL: String
            var durationSec: Double
            var qualityLabel: String? = nil
            var entitlement: String? = nil
            var streamURL: String? = nil
            var artistId: String? = nil
            var albumId: String? = nil
            var pluginId: String? = nil
            var extraHash: String? = nil
        }
        struct MusicPlaylistItem: Codable {
            var id: String
            var name: String
            var subtitle: String
            var createdAtMs: Int64
            var coverURL: String? = nil
            var tracks: [MusicTrackItem]
        }
        struct MusicNASItem: Codable {
            var id: String
            var kind: String
            var name: String
            var serverURL: String
            var username: String
            var password: String
            var enabled: Bool
        }
        struct MusicSourceItem: Codable {
            var id: String
            var kind: String
            var enabled: Bool
            var customCookie: String? = nil
            var accountNickname: String? = nil
            var accountAvatarURL: String? = nil
            var updatedAtMs: Int64? = nil
            var loggedOutAtMs: Int64? = nil
        }
        struct LXSourceItem: Codable {
            var id: String
            var name: String
            var description: String? = nil
            var version: String? = nil
            var author: String? = nil
            var homepage: String? = nil
            var sourceURL: String? = nil
            var script: String
            var enabled: Bool
            var sources: [String: LXDeclaredPlatform]? = nil
            var addedAtMs: Int64
        }
        struct MusicFreePluginItem: Codable {
            var id: String
            var name: String
            var version: String? = nil
            var author: String? = nil
            var srcUrl: String? = nil
            var sourceURL: String? = nil
            var script: String
            var enabled: Bool
            var capabilities: [String]? = nil
            var supportedSearchType: [String]? = nil
            var addedAtMs: Int64
        }
        struct MusicFreeSubItem: Codable {
            var id: String
            var url: String
            var name: String
            var updatedAtMs: Int64
            var pluginCount: Int? = nil
        }
        struct MusicData: Codable {
            var favorites: [MusicTrackItem]? = nil
            var recents: [MusicTrackItem]? = nil
            var playlists: [MusicPlaylistItem]? = nil
            var nasConfigs: [MusicNASItem]? = nil
            var sources: [MusicSourceItem]? = nil
            var syncMeta: MusicSyncMeta? = nil
            var lxSources: [LXSourceItem]? = nil
            var preferLXSource: Bool? = nil
            var musicFreePlugins: [MusicFreePluginItem]? = nil
            var musicFreeSubscriptions: [MusicFreeSubItem]? = nil
        }
        /// 外观与字号：强调色、字号倍率、按角色的局部字体覆盖。
        struct AppearanceData: Codable {
            var accent: String? = nil
            var accentCustom: String? = nil
            /// 自定义色板（十六进制）。旧备份没有这个字段，解码时保持 nil。
            var accentColors: [String]? = nil
            var textScale: Double? = nil
            var fontRoles: String? = nil
            /// 自定义字体族名（1.0.52 起）：备份不带字体文件本体，只带族名；
            /// 恢复时本机没有该族会在结果里提示需重新导入，不再静默回落。
            var fontSelectedFamily: String? = nil
            var fontFamilies: [String]? = nil
            /// 自定义字体颜色（浅/深各一份，1.0.50 起）：nil = 旧备份无此字段，保持本机现值；
            /// 空字符串 = 该模式跟随主题（已恢复默认），恢复时清掉本机对应颜色。
            var fontColorLight: String? = nil
            var fontColorDark: String? = nil
            /// 自定义背景卡片透明度（1.0.50 起）。
            var cardOpacity: Double? = nil
            /// 页面显示开关（1.0.50 起）：首页/我的页继续观看（后拆分，旧备份无后者）/ 观看历史 / 我的收藏。
            var showHomeContinue: Bool? = nil
            var showProfileContinue: Bool? = nil
            var showHomeHistory: Bool? = nil
            var showHomeFavorites: Bool? = nil
            /// 视觉主题 rawValue（默认档材质 / doodle_gold 手绘金）：nil = 旧备份无此字段，保持本机现值。
            var visualTheme: String? = nil
        }
        struct ContentFilterData: Codable {
            var cjk: [String]
            var latin: [String]
            var nonConsent: [String]
            var updatedAtMs: Int64
        }

        var progress: [Progress]? = nil
        var progressMeta: WatchHistoryMeta? = nil
        var favorites: [Favorite]? = nil
        var favoritesMeta: FavoritesMeta? = nil
        var searchHistory: [String]? = nil
        var searchHistoryMeta: SearchHistoryMeta? = nil
        var cmsSites: [CMSSiteItem]? = nil
        var pluginSubscriptions: [PluginSubItem]? = nil
        var pluginBundles: [PluginBundleItem]? = nil
        var tgChannels: [TGChannelItem]? = nil
        var mangaFavorites: [MangaItem]? = nil
        var mangaProgress: [MangaProgressItem]? = nil
        var mangaFavMeta: MangaFavMeta? = nil
        var mangaProgressMeta: MangaProgressMeta? = nil
        var novelBooks: [NovelBookItem]? = nil
        var novelProgress: [NovelProgressItem]? = nil
        var novelMeta: NovelShelfMeta? = nil
        var legadoReplaceRulesJson: String? = nil
        var legadoAuth: LegadoAuthData? = nil
        var music: MusicData? = nil
        var hongguoAccount: HongguoWebAccount.PortableAuth? = nil
        var contentFilter: ContentFilterData? = nil
        var appearance: AppearanceData? = nil
        var pluginAccounts: [String: PluginAccountItem]? = nil
        var homePrefs: HomePrefs? = nil
        var adultUnlocked: Bool? = nil
        var adStripEnabled: Bool? = nil
        /// 配置类集合的删除记录（集合名 → 条目 id → 删除时间毫秒），见 `shared/sync/README.md`。
        var configTombstones: [String: [String: Int64]]? = nil
        /// 成就徽章：解锁记录、连续天数、佩戴选择与行为标记。
        var achievements: AchievementArchive? = nil
        /// 本机账号的展示信息：昵称、个性签名、头像形状与头像框，
        /// 以及头像源图 + 归一化裁剪参数（还原后可继续无损改形状，不必重选图）。
        struct ProfileData: Codable {
            var nickname: String? = nil
            var signature: String? = nil
            var avatarShape: String? = nil
            var avatarFrame: String? = nil
            /// 自定义头像框 PNG（透明图，Codable 以 base64 落盘）；nil = 旧备份无此字段，保持本机现值。
            var avatarFrameCustomPNG: Data? = nil
            /// 压缩后的头像源图（JPEG，Codable 以 base64 落盘）。
            var avatarSourceJPEG: Data? = nil
            /// 归一化裁剪参数：框边长 / 图片短边、框中心 / 图片宽高。
            var avatarCropScale: Double? = nil
            var avatarCropX: Double? = nil
            var avatarCropY: Double? = nil
            /// 生日（yyyy-MM-dd）与 MBTI：都进备份，换机不丢。
            var birthday: String? = nil
            var mbti: String? = nil
            /// 「我的」页显示开关：nil = 旧备份没有该字段，保持本机现值。
            var showDays: Bool? = nil
            var showStreak: Bool? = nil
            var showBirthdayDate: Bool? = nil
            var showZodiac: Bool? = nil
            var showMBTI: Bool? = nil
            var showBadgeRow: Bool? = nil
            /// 1.0.47 及更早的合并开关：只在还原旧备份时用来铺三个独立开关。
            var showTraits: Bool? = nil
            /// 已移除的「观看历史分组」开关：只为能解出旧备份而保留，不还原。
            var showHistoryGroup: Bool? = nil
            /// 会员状态（昵称旁自定标识）：nil = 旧备份无此字段，保持本机现值。
            var memberEnabled: Bool? = nil
            var memberText: String? = nil
            var memberIcon: String? = nil
            var memberColor: String? = nil
        }
        var profile: ProfileData? = nil
    }

    struct RestoreSummary: Equatable {
        var plugins: Int = 0
        var cmsSites: Int = 0
        var favorites: Int = 0
        var history: Int = 0
        var bookSources: Int = 0
        var books: Int = 0
        /// 备份里有、本机没导入的字体族名（需用户重新导入字体文件）。
        var missingFonts: [String] = []

        var toastText: String {
            var parts: [String] = []
            if plugins > 0 { parts.append("插件 \(plugins) 个") }
            if cmsSites > 0 { parts.append("采集站 \(cmsSites) 个") }
            if favorites > 0 { parts.append("收藏 \(favorites) 部") }
            if history > 0 { parts.append("历史 \(history) 条") }
            if bookSources > 0 { parts.append("书源 \(bookSources) 个") }
            if books > 0 { parts.append("书籍 \(books) 本") }
            var text = parts.isEmpty ? "已恢复备份设置" : "已恢复：" + parts.joined(separator: " · ")
            if !missingFonts.isEmpty {
                text += "；字体 \(missingFonts.joined(separator: "、")) 本机未导入，请在外观 → 字体里重新导入"
            }
            return text
        }
    }

    enum BackupError: LocalizedError {
        case invalidFormat
        case corruptData

        var errorDescription: String? {
            switch self {
            case .invalidFormat: return "不是有效的 AidenK 备份文件（.idjbackup）"
            case .corruptData: return "备份文件已损坏或版本不受支持"
            }
        }
    }

    nonisolated static func isBackupData(_ data: Data) -> Bool {
        if data.count >= binaryHeader.count, data.prefix(binaryHeader.count) == binaryHeader {
            return true
        }
        guard data.first == UInt8(ascii: "{") else { return false }
        let head = String(decoding: data.prefix(256), as: UTF8.self)
        return head.contains("\"\(magicString)\"")
    }

    // MARK: Export

    static func createBackupData(preserving carryover: RemoteCarryover? = nil, tombstones: SyncTombstones? = nil) async throws -> Data {
        await MainActor.run { LibraryStore.shared.flush() }

        let defaultsSnap: [String: Any] = await MainActor.run {
            let all = UserDefaults.standard.dictionaryRepresentation()
            var filtered: [String: Any] = [:]
            for (k, v) in all where shouldBackupDefaultsKey(k) {
                if PropertyListSerialization.propertyList(v, isValidFor: .binary) {
                    filtered[k] = v
                }
            }
            return filtered
        }

        let appVer: String = await MainActor.run {
            let info = Bundle.main.infoDictionary
            let s = info?["CFBundleShortVersionString"] as? String ?? "1.6"
            let b = info?["CFBundleVersion"] as? String ?? "0"
            return "\(s) (\(b))"
        }

        // 凭据不进备份/同步：红果登录、音乐 cookie、NAS 密码、书源登录、
        // 插件 cookie/storage 一律排除；恢复只合并非敏感配置，不覆盖本机登录。
        let portableSnap: PortableData = await MainActor.run {
            var snapshot = buildPortableSnapshot(hongguoAccount: nil)
            snapshot.configTombstones = tombstones?.isEmpty == false ? tombstones : nil
            return snapshot
        }

        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var archive = Archive(appVersion: appVer)
            archive.portable = portableSnap
            archive.androidPrefsBase64 = carryover?.androidPrefsBase64

            if !defaultsSnap.isEmpty {
                let plist = try PropertyListSerialization.data(fromPropertyList: defaultsSnap, format: .binary, options: 0)
                archive.defaultsPlistBase64 = plist.base64EncodedString()
            }

            // 1. Installed plugins & per-plugin files
            let pluginsRoot = PluginPaths.root
            let indexURL = pluginsRoot.appendingPathComponent("index.json")
            if let indexData = try? Data(contentsOf: indexURL),
               let sanitized = sanitizedPluginIndexData(indexData) {
                archive.pluginsIndexBase64 = sanitized.base64EncodedString()
            }
            if let children = try? fm.contentsOfDirectory(at: pluginsRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for dir in children {
                    guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let dirName = dir.lastPathComponent
                    guard isSafeSingleName(dirName) else { continue }
                    var filesMap: [String: String] = [:]
                    let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles])) ?? []
                    for f in items {
                        let name = f.lastPathComponent
                        guard name != "plugin.log", name != "log.txt",
                              name != "cookies.plist", name != "storage.json",
                              isSafeSingleName(name) else { continue }
                        let rv = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                        guard rv?.isRegularFile == true, (rv?.fileSize ?? 0) <= (4 << 20),
                              let d = try? Data(contentsOf: f) else { continue }
                        filesMap[name] = d.base64EncodedString()
                    }
                    if !filesMap.isEmpty {
                        archive.pluginFiles[dirName] = filesMap
                    }
                }
            }

            // 2. Legado book sources（先等待未落盘的写入，避免读到旧文件）
            LegadoSourceStore.waitForPendingWrites()
            if let legadoData = try? Data(contentsOf: LegadoSourceStore.file), legadoData.count <= (32 << 20) {
                archive.legadoSourcesBase64 = sanitizedLegadoSourcesData(legadoData).base64EncodedString()
            }

            // 4. Imported local novel texts & covers (skip web `ch/` chapter cache)
            let novelsRoot = NovelStore.root
            var novelBytes = 0
            if let bookDirs = try? fm.contentsOfDirectory(at: novelsRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for dir in bookDirs {
                    guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let bookID = dir.lastPathComponent
                    guard isSafeSingleName(bookID) else { continue }
                    for leaf in ["book.txt", "cover"] {
                        let f = dir.appendingPathComponent(leaf)
                        guard let rv = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                              rv.isRegularFile == true,
                              let size = rv.fileSize, size <= (12 << 20),
                              novelBytes + size <= (32 << 20),
                              let d = try? Data(contentsOf: f) else { continue }
                        archive.novelFiles["\(bookID)/\(leaf)"] = d.base64EncodedString()
                        novelBytes += d.count
                    }
                }
            }
            // Carry over Android-only novel metadata/files (e.g. `android-books/*`, `novel-local.txt`) untouched.
            if let extra = carryover?.extraNovelFiles {
                for (rel, b64) in extra where archive.novelFiles[rel] == nil && isSafeRelativePath(rel) {
                    if rel == "novel-local.txt" || rel.hasPrefix("android-books/") {
                        archive.novelFiles[rel] = b64
                    }
                }
            }

            return try encodeArchive(archive)
        }.value
    }

    @MainActor
    static func exportTemporaryFile() async throws -> URL {
        let data = try await createBackupData()
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmm"
        let stamp = df.string(from: Date())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BackupExport", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("i短剧备份-\(stamp).\(fileExtension)")
        try data.write(to: url, options: .atomic)
        // Keep Documents/AutoBackup synchronized whenever the user exports manually.
        Task.detached(priority: .utility) { writeAutoBackupFile(data) }
        return url
    }

    // MARK: Restore (Smart Merge)

    /// - Parameter removals: WebDAV 三方合并算出的本机待删条目与键；手动恢复备份时为空。
    static func restore(from rawData: Data, removing removals: SyncRemovals = .none) async throws -> RestoreSummary {
        guard isBackupData(rawData) else { throw BackupError.invalidFormat }
        await MainActor.run { LibraryStore.shared.flush() }
        // 动手前拍一张状态快照：结束时用它判断这一轮恢复到底有没有真的改动本机数据。
        let before = await HomeRestoreSnapshot.capture()

        let decoded: (archive: Archive, legadoSources: [LegadoSource]) = try await Task.detached(priority: .userInitiated) {
            // 预检全部在动手前完成：解码/脱敏/限额、defaults 可解析、书源可解析、
            // 每个插件验哈希与作者签名。任一整包级问题直接抛错，本机数据原样不动；
            // 单个插件校验不过只跳过该插件，不覆盖本机已有版本。
            let archive = try decodeArchive(rawData)
            guard archive.magic == magicString else { throw BackupError.invalidFormat }
            let fm = FileManager.default
            if let plistB64 = archive.defaultsPlistBase64 {
                guard let plistData = Data(base64Encoded: plistB64),
                      (try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)) is [String: Any]
                else { throw BackupError.corruptData }
            }
            var legadoList: [LegadoSource] = []
            if let legB64 = archive.legadoSourcesBase64,
               let legData = Data(base64Encoded: legB64) {
                legadoList = (try? JSONDecoder().decode([LegadoSource].self, from: legData))
                    ?? (try? LegadoSourceStore.parse(legData))
                    ?? []
            }

            struct PluginPlan {
                var manifest: PluginManifest
                var entryData: Data
                var record: InstalledPlugin
            }
            let pluginsRoot = PluginPaths.root
            let indexURL = pluginsRoot.appendingPathComponent("index.json")
            let existingPlugins = SafeStoreCodec.decodeArray(
                InstalledPlugin.self, from: try? Data(contentsOf: indexURL), label: "plugins.index") ?? []
            var incomingRecords: [String: InstalledPlugin] = [:]
            if let idxB64 = archive.pluginsIndexBase64, let idxData = Data(base64Encoded: idxB64),
               let records = SafeStoreCodec.decodeArray(InstalledPlugin.self, from: idxData, label: "backup.pluginsIndex") {
                for record in records where incomingRecords[record.id] == nil {
                    incomingRecords[record.id] = record
                }
            }
            var pluginPlans: [PluginPlan] = []
            for (dirName, files) in archive.pluginFiles where isSafeSingleName(dirName) {
                let manifest: PluginManifest?
                if let manifestB64 = files["manifest.json"], let manifestData = Data(base64Encoded: manifestB64) {
                    manifest = try? PluginManifest.decode(manifestData)
                } else {
                    manifest = incomingRecords[dirName]?.manifest
                }
                guard let manifest, manifest.id == dirName, manifest.problems().isEmpty,
                      isSafeSingleName(manifest.entry),
                      let entryB64 = files[manifest.entry],
                      let entryData = Data(base64Encoded: entryB64),
                      String(data: entryData, encoding: .utf8) != nil else { continue }
                let local = existingPlugins.first { $0.id == manifest.id }
                guard let verified = try? PluginSignature.verify(
                    manifest: manifest, entryData: entryData,
                    pinnedPublicKey: local?.publicKey) else { continue }
                var record = incomingRecords[manifest.id] ?? local
                    ?? InstalledPlugin(manifest: manifest, fileHashes: [:], origin: "备份恢复")
                record.manifest = manifest
                record.fileHashes = verified.fileHashes
                record.publicKey = verified.publicKey ?? local?.publicKey
                // secret/secure 设置不从备份来：保留本机已有值。
                let secretKeys = Set((manifest.settings ?? [])
                    .filter { $0.type == "secret" || $0.secure == true }.map(\.key))
                record.settings = record.settings.filter { !secretKeys.contains($0.key) }
                if let local {
                    for key in secretKeys {
                        if let value = local.settings[key] { record.settings[key] = value }
                    }
                }
                pluginPlans.append(PluginPlan(manifest: manifest, entryData: entryData, record: record))
            }

            var novelPlan: [(rel: String, bytes: Data)] = []
            for (rel, b64) in archive.novelFiles
            where isSafeRelativePath(rel) && rel != "novel-local.txt" && !rel.hasPrefix("android-books/") {
                guard let bytes = Data(base64Encoded: b64) else { throw BackupError.corruptData }
                novelPlan.append((rel, bytes))
            }

            // 预检通过才动手：先执行同步删除，再写插件文件与索引（索引最后写）。
            await MainActor.run { removePluginsBeforeRestore(removals) }
            let sortedEncoder = JSONEncoder()
            sortedEncoder.outputFormatting = [.sortedKeys]
            for plan in pluginPlans {
                let targetDir = pluginsRoot.appendingPathComponent(plan.manifest.id, isDirectory: true)
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                let entryURL = targetDir.appendingPathComponent(plan.manifest.entry)
                if (try? Data(contentsOf: entryURL)) != plan.entryData {
                    try plan.entryData.write(to: entryURL, options: .atomic)
                }
                let manifestURL = targetDir.appendingPathComponent("manifest.json")
                let manifestData = try sortedEncoder.encode(plan.manifest)
                if (try? Data(contentsOf: manifestURL)) != manifestData {
                    try manifestData.write(to: manifestURL, options: .atomic)
                }
            }
            if !pluginPlans.isEmpty {
                let currentPlugins = SafeStoreCodec.decodeArray(
                    InstalledPlugin.self, from: try? Data(contentsOf: indexURL), label: "plugins.index") ?? []
                let planIDs = Set(pluginPlans.map(\.manifest.id))
                let merged = pluginPlans.map(\.record)
                    + currentPlugins.filter { !planIDs.contains($0.id) }
                if merged != currentPlugins {
                    try sortedEncoder.encode(merged).write(to: indexURL, options: .atomic)
                }
            }

            // Legacy TVBox files are ignored on restore (kept in Archive schema for backup compatibility).
            if !novelPlan.isEmpty {
                let novelsRoot = NovelStore.root
                for (rel, bytes) in novelPlan {
                    let dest = novelsRoot.appendingPathComponent(rel)
                    if !fm.fileExists(atPath: dest.path) {
                        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try bytes.write(to: dest, options: .atomic)
                    }
                }
            }
            return (archive, legadoList)
        }.value

        // 5. Merge UserDefaults & reload live stores on MainActor
        await MainActor.run {
            applyRemovalsBeforeMerge(removals)
            if let plistB64 = decoded.archive.defaultsPlistBase64,
               let plistData = Data(base64Encoded: plistB64),
               let incoming = (try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)) as? [String: Any] {
                mergeDefaults(incoming, into: UserDefaults.standard)
            }
            if let portable = decoded.archive.portable {
                applyPortable(portable)
            }
        }
        // 写回完成后再比一次：文件哈希在后台线程做，随后的 Store 重载只读不写，不算进这次比对。
        let changed = await HomeRestoreSnapshot.capture().differs(from: before)
        await MainActor.run {
            if changed {
                reloadStoresAfterRestore()
                ActorRankStore.shared.invalidate()
            }
            // 只有真改动了本机数据才清首页缓存；备份与本机一致时首页与各 Store 都保持原样。
            BoardCache.shared.reloadIfChanged(changed)
            if !decoded.legadoSources.isEmpty {
                _ = LegadoSourceStore.shared.add(decoded.legadoSources)
            } else {
                LegadoSourceStore.shared.reloadFromDisk()
            }
        }

        let summary = await MainActor.run {
            var summary = RestoreSummary(
                plugins: PluginStore.shared.plugins.count,
                cmsSites: 0,
                favorites: LibraryStore.shared.allFavorites.count,
                history: LibraryStore.shared.progress.count,
                bookSources: LegadoSourceStore.shared.sources.count,
                books: NovelStore.shared.books.count
            )
            if let ap = decoded.archive.portable?.appearance {
                let local = Set(AppFontStore.shared.families.map(\.id))
                var wanted = ap.fontFamilies ?? []
                if let selected = ap.fontSelectedFamily, !wanted.contains(selected) { wanted.append(selected) }
                summary.missingFonts = wanted.filter { !local.contains($0) }
            }
            return summary
        }
        Task { await writeAutoBackupIfNeeded(force: true) }
        return summary
    }

    /// 恢复写回后重载所有与恢复相关的 Store。没有实际改动时不必调用：重载本身会重置剧星榜等首页状态。
    @MainActor
    private static func reloadStoresAfterRestore() {
        PluginStore.shared.reloadFromDisk()
        PluginAccountManager.shared.reloadFromDefaults()
        SourceGate.shared.reloadFromDefaults()
        LibraryStore.shared.reloadFromDefaults()
        MangaStore.shared.reloadFromDefaults()
        NovelStore.shared.reloadFromDefaults()
        NovelPrefs.shared.reloadFromDefaults()
        TGStore.shared.reloadFromDefaults()
        MusicStore.shared.reloadFromDefaults()
        LXMusicSourceStore.shared.reloadFromDisk()
        MusicFreePluginStore.shared.reloadFromDisk()
        ContentFilterStore.shared.reloadFromDefaults()
        LegadoSourceState.reloadFromDefaults()
        LegadoCookies.reloadFromDefaults()
        LegadoVars.reloadFromDefaults()
        AppThemeStore.shared.reloadFromDefaults()
        DanmakuSettings.shared.reloadFromDefaults()
        // 背景 / 音效 / 续播策略恢复后即时生效，不等重启（收敛批7）。
        AppBackgroundStore.shared.reloadFromDefaults()
        MusicFXStore.shared.reloadFromDefaults()
        AppAudioArbiter.shared.reloadFromDefaults()
    }

    // MARK: Automatic Files-App Anti-Revoke Snapshot

    private nonisolated(unsafe) static var lastAutoBackupAt: Date?
    private nonisolated static let autoLock = NSLock()

    static func writeAutoBackupIfNeeded(force: Bool = false) async {
        // Skip during XCTest / screenshot harness runs.
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["STV_SHOTS"] == "1" { return }

        let hasUserData = await MainActor.run {
            !PluginStore.shared.plugins.isEmpty
                || !PluginStore.shared.subscriptions.isEmpty
                || !LibraryStore.shared.allFavorites.isEmpty
                || !LibraryStore.shared.progress.isEmpty
                || !LegadoSourceStore.shared.sources.isEmpty
                || !NovelStore.shared.books.isEmpty
                || !MangaStore.shared.favorites.isEmpty
        }
        guard hasUserData else { return }

        let shouldRun: Bool = autoLock.withLock {
            if !force, let last = lastAutoBackupAt, Date().timeIntervalSince(last) < 45 {
                return false
            }
            lastAutoBackupAt = Date()
            return true
        }
        guard shouldRun else { return }

        guard let data = try? await createBackupData() else { return }
        await Task.detached(priority: .utility) {
            writeAutoBackupFile(data)
        }.value
    }

    private nonisolated static func writeAutoBackupFile(_ data: Data) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("AutoBackup", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let latest = dir.appendingPathComponent("latest.\(fileExtension)")
        try? data.write(to: latest, options: .atomic)
        let readme = dir.appendingPathComponent("防掉签恢复说明.txt")
        if !FileManager.default.fileExists(atPath: readme.path) {
            let note = """
            i短剧 自动防掉签备份目录
            ------------------------
            1. latest.idjbackup 会在 App 退到后台或导出备份时自动更新，包含你的已安装插件、片源、观看进度、收藏、书源与小说进度。
            2. 如果以后签名证书过期/掉签导致无法打开 App，请【先不要急着删数据】：
               先在系统自带「文件」App →「我的 iPhone」→「i短剧」→「AutoBackup」中把 latest.idjbackup 复制保存到别的目录（如 iCloud 云盘或下载项）。
            3. 卸载旧包并安装新签名的 AidenK 后，打开「我的 → 数据备份与迁移 → 从备份文件恢复」，选择 latest.idjbackup 即可一键无损恢复。
            """
            try? Data(note.utf8).write(to: readme, options: .atomic)
        }
    }

    // MARK: Serialization & Merge Helpers

    nonisolated static func encodeArchive(_ archive: Archive) throws -> Data {
        let json = try JSONEncoder().encode(sanitizedArchive(archive))
        if let compressed = try? (json as NSData).compressed(using: .zlib) as Data {
            var out = binaryHeader
            out.append(compressed)
            return out
        }
        return json
    }

    nonisolated static func decodeArchive(_ raw: Data) throws -> Archive {
        guard raw.count <= maxArchiveBytes else { throw BackupError.corruptData }
        let jsonData: Data
        if raw.count >= binaryHeader.count, raw.prefix(binaryHeader.count) == binaryHeader {
            jsonData = try boundedDecompress(raw.dropFirst(binaryHeader.count))
        } else {
            jsonData = raw
        }
        guard jsonData.count <= maxDecompressedBytes else { throw BackupError.corruptData }
        let archive: Archive
        if let decoded = try? JSONDecoder().decode(Archive.self, from: jsonData) {
            archive = decoded
        } else {
            archive = try decodeWithEmptyPeerSections(jsonData)
        }
        let sanitized = sanitizedArchive(archive)
        try validateArchiveLimits(sanitized)
        return sanitized
    }

    /// 流式解压并封顶输出：zip bomb 在分配到上限前就被拒绝，
    /// 而不是先把几 GB 解进内存再量大小。
    private nonisolated static func boundedDecompress(_ payload: Data) throws -> Data {
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
                                        dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
                                        src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw BackupError.corruptData
        }
        defer { compression_stream_destroy(&stream) }
        var output = Data()
        output.reserveCapacity(min(maxDecompressedBytes, max(payload.count * 4, 1 << 20)))
        let chunkSize = 1 << 20
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var status = COMPRESSION_STATUS_OK
        try payload.withUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) in
            guard let base = rawBuffer.baseAddress else { throw BackupError.corruptData }
            stream.src_ptr = base.assumingMemoryBound(to: UInt8.self)
            stream.src_size = payload.count
            repeat {
                let produced: Int = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.dst_ptr = buffer.baseAddress!
                    stream.dst_size = chunkSize
                    status = compression_stream_process(&stream, 0)
                    return chunkSize - stream.dst_size
                }
                if produced > 0 {
                    output.append(contentsOf: chunk.prefix(produced))
                    guard output.count <= maxDecompressedBytes else { throw BackupError.corruptData }
                }
                guard status == COMPRESSION_STATUS_OK || status == COMPRESSION_STATUS_END else {
                    throw BackupError.corruptData
                }
            } while status != COMPRESSION_STATUS_END
        }
        return output
    }

    /// Desktop-first exports omit the peer-native snapshot sections (`pluginFiles` / `tvboxFiles` /
    /// `novelFiles`). Swift's synthesized Codable rejects those missing keys even though the
    /// properties carry defaults, so re-inject empty dictionaries instead of surfacing
    /// `corruptData` for an otherwise valid archive.
    private nonisolated static func decodeWithEmptyPeerSections(_ jsonData: Data) throws -> Archive {
        guard var obj = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else {
            throw BackupError.corruptData
        }
        for key in ["pluginFiles", "tvboxFiles", "novelFiles"] where obj[key] == nil {
            obj[key] = [String: Any]()
        }
        guard let patched = try? JSONSerialization.data(withJSONObject: obj) else { throw BackupError.corruptData }
        if let archive = try? JSONDecoder().decode(Archive.self, from: patched) { return archive }
        // 系统边界容错：portable 中某个字段（例如桌面端格式的音乐收藏）解码失败时只丢弃该字段或该条。
        if let portable = obj["portable"] as? [String: Any] { obj["portable"] = sanitizedPortable(portable) }
        guard let sanitized = try? JSONSerialization.data(withJSONObject: obj),
              let archive = try? JSONDecoder().decode(Archive.self, from: sanitized) else {
            throw BackupError.corruptData
        }
        return archive
    }

    nonisolated static func shouldBackupDefaultsKey(_ k: String) -> Bool {
        guard k.hasPrefix("stv.") || k.hasPrefix("novel.") || k.hasPrefix("legado.") else { return false }
        // 设备本地键（WebDAV 凭据、红果登录、设备 ID、播放内核等）不导出也不导入。
        return !SyncDefaultsKeys.isDeviceLocal(k)
    }

    // MARK: 凭据排除与归档限额

    /// 归档体积上限：手动导入 UI 已限 128MB，这里在解码层再兜底，
    /// 解压后 JSON 与各段解码后总量都封顶，防 zip bomb / 超大恢复写爆磁盘。
    private nonisolated static let maxArchiveBytes = 128 << 20
    private nonisolated static let maxDecompressedBytes = 192 << 20
    private nonisolated static let maxSectionBytes = 32 << 20
    private nonisolated static let maxTotalFileBytes = 160 << 20

    /// 解码后统一脱敏：旧备份/对端同步来的凭据字段在这里被剥掉，
    /// 后续合并、恢复、再上传都只见到脱敏版本。
    nonisolated static func sanitizedArchive(_ input: Archive) -> Archive {
        var archive = input
        if var portable = archive.portable {
            portable.hongguoAccount = nil
            if var bundles = portable.pluginBundles {
                for i in bundles.indices {
                    bundles[i].cookies = nil
                    bundles[i].storageJson = nil
                    if let settings = bundles[i].settings,
                       let data = bundles[i].bundleText.data(using: .utf8),
                       let bundle = try? JSONDecoder().decode(PluginBundle.self, from: data) {
                        let secretKeys = Set((bundle.manifest.settings ?? [])
                            .filter { $0.type == "secret" || $0.secure == true }.map(\.key))
                        bundles[i].settings = settings.filter { !secretKeys.contains($0.key) }
                    }
                }
                portable.pluginBundles = bundles
            }
            if var auth = portable.legadoAuth {
                auth.cookies = nil
                if var states = auth.states {
                    for src in Array(states.keys) {
                        states[src]?.loginInfo = nil
                        states[src]?.loginHeader = nil
                        states[src]?.webLogin = nil
                    }
                    auth.states = states
                }
                portable.legadoAuth = auth
            }
            if var music = portable.music {
                if var nas = music.nasConfigs {
                    for i in nas.indices { nas[i].password = "" }
                    music.nasConfigs = nas
                }
                if var sources = music.sources {
                    for i in sources.indices { sources[i].customCookie = nil }
                    music.sources = sources
                }
                portable.music = music
            }
            archive.portable = portable
        }
        for dir in Array(archive.pluginFiles.keys) {
            archive.pluginFiles[dir]?.removeValue(forKey: "cookies.plist")
            archive.pluginFiles[dir]?.removeValue(forKey: "storage.json")
            archive.pluginFiles[dir]?.removeValue(forKey: "plugin.log")
            archive.pluginFiles[dir]?.removeValue(forKey: "log.txt")
        }
        if let b64 = archive.pluginsIndexBase64, let data = Data(base64Encoded: b64),
           let sanitized = sanitizedPluginIndexData(data) {
            archive.pluginsIndexBase64 = sanitized.base64EncodedString()
        }
        if let b64 = archive.legadoSourcesBase64, let data = Data(base64Encoded: b64) {
            archive.legadoSourcesBase64 = sanitizedLegadoSourcesData(data).base64EncodedString()
        }
        if let b64 = archive.defaultsPlistBase64, let data = Data(base64Encoded: b64),
           let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
            let filtered = plist.filter { !SyncDefaultsKeys.isSensitive($0.key) }
            if filtered.count != plist.count,
               let out = try? PropertyListSerialization.data(fromPropertyList: filtered, format: .binary, options: 0) {
                archive.defaultsPlistBase64 = out.base64EncodedString()
            }
        }
        return archive
    }

    /// 插件索引脱敏：secret/secure 设置值不进备份（secret 本在钥匙串，
    /// secure 文本设置此前会明文进 index）。
    nonisolated static func sanitizedPluginIndexData(_ data: Data) -> Data? {
        guard var records = SafeStoreCodec.decodeArray(InstalledPlugin.self, from: data, label: "backup.pluginsIndex") else {
            return nil
        }
        for i in records.indices {
            let secretKeys = Set((records[i].manifest.settings ?? [])
                .filter { $0.type == "secret" || $0.secure == true }.map(\.key))
            records[i].settings = records[i].settings.filter { !secretKeys.contains($0.key) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(records)
    }

    /// 书源定义里的 header 可能带 Cookie/Authorization，导出/恢复前剥掉。
    nonisolated static func sanitizedLegadoSourcesData(_ data: Data) -> Data {
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              var rows = raw as? [[String: Any]] else { return data }
        for i in rows.indices {
            if let header = rows[i]["header"] as? String {
                rows[i]["header"] = sanitizedHeaderString(header)
            }
        }
        return (try? JSONSerialization.data(withJSONObject: rows)) ?? data
    }

    nonisolated static func sanitizedHeaderString(_ header: String) -> String {
        func isCredentialHeader(_ name: String) -> Bool {
            let n = name.lowercased()
            return n == "cookie" || n == "authorization" || n == "proxy-authorization"
                || n.contains("token") || n.contains("api-key") || n.contains("apikey")
                || n.contains("secret") || n.contains("password")
        }
        if let data = header.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let filtered = obj.filter { !isCredentialHeader($0.key) }
            if let out = try? JSONSerialization.data(withJSONObject: filtered) {
                return String(decoding: out, as: UTF8.self)
            }
            return header
        }
        return header.components(separatedBy: "\n")
            .filter { line in
                guard let colon = line.firstIndex(of: ":") else { return true }
                return !isCredentialHeader(String(line[..<colon]).trimmingCharacters(in: .whitespaces))
            }
            .joined(separator: "\n")
    }

    /// 恢复前限额校验：条目数、单文件与总量都封顶；超限整包拒绝，
    /// 不做一半恢复。
    nonisolated static func validateArchiveLimits(_ archive: Archive) throws {
        func decodedSize(_ b64: String?) throws -> Int {
            guard let b64 else { return 0 }
            // base64 解码后大小上界，避免先解码再量。
            let approx = b64.count / 4 * 3 + 3
            guard approx <= maxSectionBytes else { throw BackupError.corruptData }
            guard let data = Data(base64Encoded: b64) else { throw BackupError.corruptData }
            return data.count
        }
        var total = 0
        total += try decodedSize(archive.defaultsPlistBase64)
        total += try decodedSize(archive.pluginsIndexBase64)
        total += try decodedSize(archive.legadoSourcesBase64)
        total += try decodedSize(archive.androidPrefsBase64)

        guard archive.pluginFiles.count <= 512 else { throw BackupError.corruptData }
        for (_, files) in archive.pluginFiles {
            guard files.count <= 8 else { throw BackupError.corruptData }
            for (_, b64) in files {
                let size = try decodedSize(b64)
                guard size <= (4 << 20) else { throw BackupError.corruptData }
                total += size
            }
        }
        guard archive.novelFiles.count <= 2048 else { throw BackupError.corruptData }
        for (_, b64) in archive.novelFiles {
            let size = try decodedSize(b64)
            guard size <= (12 << 20) else { throw BackupError.corruptData }
            total += size
        }
        guard archive.tvboxFiles.count <= 512 else { throw BackupError.corruptData }
        for (_, b64) in archive.tvboxFiles {
            let size = try decodedSize(b64)
            guard size <= (8 << 20) else { throw BackupError.corruptData }
            total += size
        }
        if let bundles = archive.portable?.pluginBundles {
            guard bundles.count <= 512 else { throw BackupError.corruptData }
            for bundle in bundles {
                guard bundle.bundleText.utf8.count <= (4 << 20),
                      (bundle.settings?.count ?? 0) <= 128 else { throw BackupError.corruptData }
                total += bundle.bundleText.utf8.count
            }
        }
        guard total <= maxTotalFileBytes else { throw BackupError.corruptData }
    }

    @MainActor
    private static func mergeDefaults(_ incoming: [String: Any], into d: UserDefaults) {
        for (key, value) in incoming where shouldBackupDefaultsKey(key) {
            switch key {
            case "stv.progress", "stv.progressMeta",
                 "stv.favorites", "stv.favoritesMeta",
                 "stv.searchHistory", "stv.searchHistoryMeta",
                 "stv.manga.favorites", "stv.manga.favMeta",
                 "stv.manga.progress", "stv.manga.progressMeta",
                 "stv.novel.books", "stv.novel.progress", "stv.novel.readTime", "stv.novel.meta",
                 "stv.music.favorites", "stv.music.recents", "stv.music.playlists", "stv.music.nas", "stv.music.sources", "stv.music.syncMeta",
                 "stv.contentFilter.cjk", "stv.contentFilter.latin", "stv.contentFilter.nonConsent", "stv.contentFilter.updatedAt":
                // Handled atomically right after the loop so collections and their LWW tombstones always merge together.
                break
            case "stv.legado.state":
                if let incMap = value as? [String: [String: String]] {
                    LegadoSourceState.mergeAll(incMap)
                }
            case "stv.legado.cookies.v1":
                if let incData = value as? Data,
                   let incList = try? JSONDecoder().decode([LegadoCookies.Stored].self, from: incData) {
                    LegadoCookies.mergeStored(incList)
                }
            case "stv.legado.vars":
                if let incMap = value as? [String: [String: String]] {
                    LegadoVars.mergeAll(incMap)
                }
            case "stv.plugin.account.profiles":
                if let incData = value as? Data,
                   let incMap = try? JSONDecoder().decode([String: PluginAccountProfile].self, from: incData) {
                    let curMap = SafeStoreCodec.decodeDictionary(PluginAccountProfile.self, defaultsKey: key, defaults: d) ?? [:]
                    let merged = curMap.merging(incMap) { _, inc in inc }
                    writeJSONDefaultIfChanged(merged, current: curMap, key: key, into: d)
                }
            default:
                // 配置项直接赋值：WebDAV 同步时本机改动已由三方合并保护（见 `SyncThreeWay`）。
                if let existing = d.object(forKey: key),
                   SyncValue.same(SyncValue(foundation: existing), SyncValue(foundation: value)) {
                    break
                }
                d.set(value, forKey: key)
            }
        }

        // Atomic tombstone-aware merge: watch history
        if incoming["stv.progress"] != nil || incoming["stv.progressMeta"] != nil {
            let curMap = SafeStoreCodec.decodeDictionary(WatchProgress.self, defaultsKey: "stv.progress", defaults: d) ?? [:]
            let curMeta = SafeStoreCodec.decode(WatchHistoryMeta.self, defaultsKey: "stv.progressMeta", defaults: d) ?? WatchHistoryMeta()
            let incMap = SafeStoreCodec.decodeDictionary(WatchProgress.self, from: incoming["stv.progress"] as? Data, label: "backup.incoming") ?? [:]
            let incMeta = (incoming["stv.progressMeta"] as? Data).flatMap { try? JSONDecoder().decode(WatchHistoryMeta.self, from: $0) } ?? WatchHistoryMeta()
            let (merged, mergedMeta) = LibraryStore.mergeWatchHistory(
                localItems: curMap,
                localMeta: curMeta,
                incomingItems: incMap,
                incomingMeta: incMeta
            )
            writeJSONDefaultIfChanged(merged, current: curMap, key: "stv.progress", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.progressMeta", into: d)
        }

        // Atomic tombstone-aware merge: favorites
        if incoming["stv.favorites"] != nil || incoming["stv.favoritesMeta"] != nil {
            let curList = SafeStoreCodec.decodeArray(HGSeries.self, defaultsKey: "stv.favorites", defaults: d) ?? []
            let curMeta = SafeStoreCodec.decode(FavoritesMeta.self, defaultsKey: "stv.favoritesMeta", defaults: d) ?? FavoritesMeta()
            let incList = SafeStoreCodec.decodeArray(HGSeries.self, from: incoming["stv.favorites"] as? Data, label: "backup.incoming") ?? []
            let incMeta = (incoming["stv.favoritesMeta"] as? Data).flatMap { try? JSONDecoder().decode(FavoritesMeta.self, from: $0) } ?? FavoritesMeta()
            let (merged, mergedMeta) = LibraryStore.mergeFavorites(
                localItems: curList,
                localMeta: curMeta,
                incomingItems: incList,
                incomingMeta: incMeta
            )
            writeJSONDefaultIfChanged(merged, current: curList, key: "stv.favorites", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.favoritesMeta", into: d)
        }

        // Atomic tombstone-aware merge: search history
        if incoming["stv.searchHistory"] != nil || incoming["stv.searchHistoryMeta"] != nil {
            let curList = SafeStoreCodec.decodeArray(String.self, defaultsKey: "stv.searchHistory", defaults: d) ?? []
            let curMeta = SafeStoreCodec.decode(SearchHistoryMeta.self, defaultsKey: "stv.searchHistoryMeta", defaults: d) ?? SearchHistoryMeta()
            let incList = SafeStoreCodec.decodeArray(String.self, from: incoming["stv.searchHistory"] as? Data, label: "backup.incoming") ?? []
            let incMeta = (incoming["stv.searchHistoryMeta"] as? Data).flatMap { try? JSONDecoder().decode(SearchHistoryMeta.self, from: $0) } ?? SearchHistoryMeta()
            let (merged, mergedMeta) = LibraryStore.mergeSearchHistory(
                localItems: curList,
                localMeta: curMeta,
                incomingItems: incList,
                incomingMeta: incMeta,
                limit: 10
            )
            writeJSONDefaultIfChanged(merged, current: curList, key: "stv.searchHistory", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.searchHistoryMeta", into: d)
        }

        // Atomic tombstone-aware merge: manga favorites
        if incoming["stv.manga.favorites"] != nil || incoming["stv.manga.favMeta"] != nil {
            let curList = SafeStoreCodec.decodeArray(MangaItem.self, defaultsKey: "stv.manga.favorites", defaults: d) ?? []
            let curMeta = SafeStoreCodec.decode(MangaFavMeta.self, defaultsKey: "stv.manga.favMeta", defaults: d) ?? MangaFavMeta()
            let incList = SafeStoreCodec.decodeArray(MangaItem.self, from: incoming["stv.manga.favorites"] as? Data, label: "backup.incoming") ?? []
            let incMeta = (incoming["stv.manga.favMeta"] as? Data).flatMap { try? JSONDecoder().decode(MangaFavMeta.self, from: $0) } ?? MangaFavMeta()
            let (merged, mergedMeta) = MangaStore.mergeFavorites(
                localItems: curList,
                localMeta: curMeta,
                incomingItems: incList,
                incomingMeta: incMeta
            )
            writeJSONDefaultIfChanged(merged, current: curList, key: "stv.manga.favorites", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.manga.favMeta", into: d)
        }

        // Atomic tombstone-aware merge: manga reading progress
        if incoming["stv.manga.progress"] != nil || incoming["stv.manga.progressMeta"] != nil {
            let curMap = SafeStoreCodec.decodeDictionary(MangaProgress.self, defaultsKey: "stv.manga.progress", defaults: d) ?? [:]
            let curMeta = SafeStoreCodec.decode(MangaProgressMeta.self, defaultsKey: "stv.manga.progressMeta", defaults: d) ?? MangaProgressMeta()
            let incMap = SafeStoreCodec.decodeDictionary(MangaProgress.self, from: incoming["stv.manga.progress"] as? Data, label: "backup.incoming") ?? [:]
            let incMeta = (incoming["stv.manga.progressMeta"] as? Data).flatMap { try? JSONDecoder().decode(MangaProgressMeta.self, from: $0) } ?? MangaProgressMeta()
            let (merged, mergedMeta) = MangaStore.mergeProgress(local: curMap, localMeta: curMeta, incoming: incMap, incomingMeta: incMeta)
            writeJSONDefaultIfChanged(merged, current: curMap, key: "stv.manga.progress", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.manga.progressMeta", into: d)
        }

        // Atomic canonical-key & tombstone merge: novel shelf + progress + readTime
        if incoming["stv.novel.books"] != nil || incoming["stv.novel.progress"] != nil || incoming["stv.novel.readTime"] != nil || incoming["stv.novel.meta"] != nil {
            let curBooks = SafeStoreCodec.decodeArray(NovelBook.self, defaultsKey: "stv.novel.books", defaults: d) ?? []
            let curProg = SafeStoreCodec.decodeDictionary(NovelProgress.self, defaultsKey: "stv.novel.progress", defaults: d) ?? [:]
            let curTime = (d.dictionary(forKey: "stv.novel.readTime") as? [String: Double]) ?? [:]
            let curMeta = SafeStoreCodec.decode(NovelShelfMeta.self, defaultsKey: "stv.novel.meta", defaults: d) ?? NovelShelfMeta()
            let incBooks = SafeStoreCodec.decodeArray(NovelBook.self, from: incoming["stv.novel.books"] as? Data, label: "backup.incoming") ?? []
            let incProg = SafeStoreCodec.decodeDictionary(NovelProgress.self, from: incoming["stv.novel.progress"] as? Data, label: "backup.incoming") ?? [:]
            let incTime = (incoming["stv.novel.readTime"] as? [String: Double]) ?? [:]
            let incMeta = (incoming["stv.novel.meta"] as? Data).flatMap { try? JSONDecoder().decode(NovelShelfMeta.self, from: $0) } ?? NovelShelfMeta()
            let merged = NovelStore.mergeState(
                localBooks: curBooks,
                localProgress: curProg,
                localReadTime: curTime,
                localMeta: curMeta,
                incomingBooks: incBooks,
                incomingProgress: incProg,
                incomingReadTime: incTime,
                incomingMeta: incMeta
            )
            writeJSONDefaultIfChanged(merged.books, current: curBooks, key: "stv.novel.books", into: d)
            writeJSONDefaultIfChanged(merged.progress, current: curProg, key: "stv.novel.progress", into: d)
            writeFoundationDefaultIfChanged(merged.readTime, current: curTime, key: "stv.novel.readTime", into: d)
            writeJSONDefaultIfChanged(merged.meta, current: curMeta, key: "stv.novel.meta", into: d)
        }

        // Atomic smart-merge: music collections & source login cookies (never blind overwrite!)
        if incoming["stv.music.favorites"] != nil || incoming["stv.music.recents"] != nil || incoming["stv.music.playlists"] != nil
            || incoming["stv.music.nas"] != nil || incoming["stv.music.sources"] != nil || incoming["stv.music.syncMeta"] != nil {
            let curFavs = SafeStoreCodec.decodeArray(MusicTrack.self, defaultsKey: MusicStore.favoritesKey, defaults: d) ?? []
            let curRecs = SafeStoreCodec.decodeArray(MusicTrack.self, defaultsKey: MusicStore.recentsKey, defaults: d) ?? []
            let curPls = SafeStoreCodec.decodeArray(MusicPlaylist.self, defaultsKey: MusicStore.playlistsKey, defaults: d) ?? []
            let curNas = SafeStoreCodec.decodeArray(MusicNASConfig.self, defaultsKey: MusicStore.nasKey, defaults: d) ?? []
            let curSrcs = SafeStoreCodec.decodeArray(MusicSourcePref.self, defaultsKey: MusicStore.sourcesKey, defaults: d) ?? MusicStore.shared.sourcePrefs
            let curMeta = SafeStoreCodec.decode(MusicSyncMeta.self, defaultsKey: MusicStore.syncMetaKey, defaults: d) ?? MusicSyncMeta()

            let incFavs = SafeStoreCodec.decodeArray(MusicTrack.self, from: incoming[MusicStore.favoritesKey] as? Data, label: "backup.incoming") ?? []
            let incRecs = SafeStoreCodec.decodeArray(MusicTrack.self, from: incoming[MusicStore.recentsKey] as? Data, label: "backup.incoming") ?? []
            let incPls = SafeStoreCodec.decodeArray(MusicPlaylist.self, from: incoming[MusicStore.playlistsKey] as? Data, label: "backup.incoming") ?? []
            let incNas = SafeStoreCodec.decodeArray(MusicNASConfig.self, from: incoming[MusicStore.nasKey] as? Data, label: "backup.incoming") ?? []
            let incSrcs = SafeStoreCodec.decodeArray(MusicSourcePref.self, from: incoming[MusicStore.sourcesKey] as? Data, label: "backup.incoming") ?? []
            let incMeta = (incoming[MusicStore.syncMetaKey] as? Data).flatMap { try? JSONDecoder().decode(MusicSyncMeta.self, from: $0) } ?? MusicSyncMeta()

            let merged = MusicStore.mergeState(
                localFavs: curFavs, localRecents: curRecs, localPlaylists: curPls, localNas: curNas, localSources: curSrcs, localMeta: curMeta,
                incomingFavs: incFavs, incomingRecents: incRecs, incomingPlaylists: incPls, incomingNas: incNas, incomingSources: incSrcs, incomingMeta: incMeta
            )
            writeJSONDefaultIfChanged(merged.favorites, current: curFavs, key: MusicStore.favoritesKey, into: d)
            writeJSONDefaultIfChanged(merged.recents, current: curRecs, key: MusicStore.recentsKey, into: d)
            writeJSONDefaultIfChanged(merged.playlists, current: curPls, key: MusicStore.playlistsKey, into: d)
            writeJSONDefaultIfChanged(merged.nas, current: curNas, key: MusicStore.nasKey, into: d)
            writeJSONDefaultIfChanged(merged.sources, current: curSrcs, key: MusicStore.sourcesKey, into: d)
            writeJSONDefaultIfChanged(merged.meta, current: curMeta, key: MusicStore.syncMetaKey, into: d)
        }

        // LWW merge: content filter word lists
        if incoming["stv.contentFilter.cjk"] != nil || incoming["stv.contentFilter.latin"] != nil || incoming["stv.contentFilter.nonConsent"] != nil {
            let curTs = Int64(d.double(forKey: "stv.contentFilter.updatedAt"))
            let incTs = Int64((incoming["stv.contentFilter.updatedAt"] as? Double) ?? 0)
            if incTs >= curTs {
                for k in ["stv.contentFilter.cjk", "stv.contentFilter.latin", "stv.contentFilter.nonConsent"] {
                    if let v = incoming[k] { d.set(v, forKey: k) }
                }
                if incTs > 0 { d.set(Double(incTs), forKey: "stv.contentFilter.updatedAt") }
            }
        }
    }

    private nonisolated static func isSafeSingleName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }

    private nonisolated static func isSafeRelativePath(_ rel: String) -> Bool {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { isSafeSingleName(String($0)) }
    }

    // MARK: Cross-Platform Portable Bridge (iOS <-> Android)

    private nonisolated static func portableSid(for series: HGSeries) -> String {
        LibraryStore.portableSid(for: series)
    }

    private nonisolated static func parsePortableSid(_ sid: String) -> (DramaSource, String) {
        LibraryStore.parsePortableSid(sid)
    }

    private nonisolated static func toPortableTrack(_ t: MusicTrack) -> PortableData.MusicTrackItem {
        PortableData.MusicTrackItem(
            id: t.id,
            source: t.source.rawValue,
            sourceTrackId: t.sourceId,
            title: t.title,
            artist: t.artist,
            album: t.album,
            coverURL: t.coverURL,
            durationSec: t.durationSec,
            qualityLabel: t.qualityLabel,
            entitlement: t.entitlement.rawValue,
            streamURL: t.streamURL,
            artistId: t.artistId,
            albumId: t.albumId,
            pluginId: t.pluginId,
            extraHash: t.extraHash
        )
    }

    private nonisolated static func fromPortableTrack(_ item: PortableData.MusicTrackItem) -> MusicTrack {
        let kind = MusicSourceKind(rawValue: item.source.lowercased()) ?? .netease
        let ent: MusicEntitlement
        switch (item.entitlement ?? "").lowercased() {
        case "preview": ent = .preview
        case "unavailable": ent = .unavailable
        default: ent = .full
        }
        return MusicTrack(
            id: item.id,
            source: kind,
            sourceId: item.sourceTrackId,
            title: item.title,
            artist: item.artist,
            album: item.album,
            coverURL: item.coverURL,
            durationSec: item.durationSec,
            qualityLabel: item.qualityLabel ?? "SQ",
            entitlement: ent,
            streamURL: item.streamURL,
            streamHeaders: nil,
            pluginId: item.pluginId,
            extraHash: item.extraHash,
            artistId: item.artistId,
            albumId: item.albumId
        )
    }

    @MainActor
    private static func buildPortableSnapshot(hongguoAccount: HongguoWebAccount.PortableAuth?) -> PortableData {
        let lib = LibraryStore.shared
        let progs = lib.progress.values.map { p in
            PortableData.Progress(
                sid: portableSid(for: p.series),
                title: p.series.title,
                cover: p.series.cover,
                epIndex: p.episodeIndex,
                ep: p.episodeNumber,
                sec: p.seconds,
                dur: p.duration,
                updatedAtMs: Int64((p.updatedAt.timeIntervalSince1970 * 1000.0).rounded())
            )
        }
        let favs = lib.allFavorites.enumerated().map { idx, s -> PortableData.Favorite in
            let psid = portableSid(for: s)
            let ts = lib.favoritesMeta.added[psid] ?? max(1, Int64(lib.allFavorites.count - idx))
            return PortableData.Favorite(
                sid: psid,
                title: s.title,
                cover: s.cover,
                updatedAtMs: ts
            )
        }
        let pluginSubs = PluginStore.shared.subscriptions.map { sub in
            PortableData.PluginSubItem(url: sub.url, name: sub.name)
        }
        var bundles: [PortableData.PluginBundleItem] = []
        // 键序固定，保证同一插件每次导出的 bundleText 相同，三方合并才不会误判为本机修改。
        let sortedKeysEncoder = JSONEncoder()
        sortedKeysEncoder.outputFormatting = [.sortedKeys]
        let pluginsRoot = PluginPaths.root
        for p in PluginStore.shared.plugins {
            let dir = pluginsRoot.appendingPathComponent(p.id, isDirectory: true)
            let entryURL = dir.appendingPathComponent(p.manifest.entry)
            if let jsData = try? Data(contentsOf: entryURL),
               let jsText = String(data: jsData, encoding: .utf8),
               let bundleData = try? sortedKeysEncoder.encode(PluginBundle(manifest: p.manifest, files: [p.manifest.entry: jsText])),
               let bundleText = String(data: bundleData, encoding: .utf8) {
                let secretKeys = Set((p.manifest.settings ?? [])
                    .filter { $0.type == "secret" || $0.secure == true }.map(\.key))
                let safeSettings = p.settings.filter { !secretKeys.contains($0.key) }
                bundles.append(PortableData.PluginBundleItem(
                    id: p.id,
                    enabled: p.enabled,
                    origin: p.origin,
                    bundleText: bundleText,
                    storageJson: nil,
                    settings: safeSettings,
                    extraDomains: p.extraDomains,
                    cookies: nil
                ))
            }
        }
        let tgs = TGStore.shared.channels.map { c in
            PortableData.TGChannelItem(username: c.username, title: c.title, isAdult: c.isAdult)
        }

        // Manga
        let mangaStore = MangaStore.shared
        let mangaProg = mangaStore.recent.prefix(100).map { p in
            PortableData.MangaProgressItem(
                item: p.item,
                chapterId: p.chapterId,
                chapterTitle: p.chapterTitle,
                chapterIndex: p.chapterIndex,
                page: p.page,
                pages: p.pageCount,
                updatedAtMs: Int64((p.updatedAt.timeIntervalSince1970 * 1000.0).rounded()),
                chapterCount: p.chapterCount
            )
        }

        // Novels (books + per-book progress + readTime + deletion tombstones)
        let novelStore = NovelStore.shared
        var chapterBudget = 24000
        let novelBooks: [PortableData.NovelBookItem] = novelStore.books.map { b in
            let ck = NovelStore.canonicalKey(for: b)
            var chItems: [PortableData.NovelChapterItem]? = nil
            if b.isWeb, let urls = b.chapterURLs, !urls.isEmpty, chapterBudget > 0 {
                let count = min(b.chapters.count, urls.count, chapterBudget)
                chapterBudget -= count
                chItems = (0..<count).map { idx in
                    PortableData.NovelChapterItem(title: b.chapters[idx].title, url: urls[idx])
                }
            }
            return PortableData.NovelBookItem(
                key: ck,
                id: b.id,
                title: b.title,
                author: b.author,
                coverURL: b.coverURL,
                format: b.format,
                sourceURL: b.sourceURL,
                bookURL: b.bookURL,
                tocURL: b.tocURL,
                addedAtMs: Int64((b.addedAt.timeIntervalSince1970 * 1000.0).rounded()),
                chapters: chItems
            )
        }
        var novelProg: [PortableData.NovelProgressItem] = []
        for b in novelStore.books {
            let ck = NovelStore.canonicalKey(for: b)
            let p = novelStore.progress[b.id]
            let rt = novelStore.readTime[b.id]
            if p != nil || (rt ?? 0) > 0 {
                let chIdx = p?.chapter ?? 0
                let chTitle = b.chapters.indices.contains(chIdx) ? b.chapters[chIdx].title : nil
                novelProg.append(PortableData.NovelProgressItem(
                    key: ck,
                    chapter: chIdx,
                    offset: p?.offset ?? 0,
                    chapterTitle: chTitle,
                    readTimeSec: rt,
                    updatedAtMs: Int64(((p?.updatedAt ?? b.addedAt).timeIntervalSince1970 * 1000.0).rounded())
                ))
            }
        }
        let replaceRulesJson: String? = {
            let s = LegadoReplaceStore.shared.snapshot()
            return s.isEmpty ? nil : LegadoReplaceStore.shared.exportJSON()
        }()

        // 书源登录凭据不进备份；只带「已退出登录」墓碑，让退出动作能同步，
        // 登录本身各设备各自登（恢复不会覆盖本机已有登录）。
        let rawLegadoStates = LegadoSourceState.snapshotAll()
        var legadoAuthStates: [String: PortableData.LegadoSourceAuthItem] = [:]
        for (src, map) in rawLegadoStates {
            let upd = Int64(map["_updatedAtMs"] ?? "0") ?? 0
            let out = Int64(map["_loggedOutAtMs"] ?? "0") ?? 0
            if out > upd {
                legadoAuthStates[src] = PortableData.LegadoSourceAuthItem(
                    loginInfo: nil, loginHeader: nil, webLogin: nil,
                    updatedAtMs: upd > 0 ? upd : nil,
                    loggedOutAtMs: out
                )
            }
        }
        let legadoAuth: PortableData.LegadoAuthData? = legadoAuthStates.isEmpty
            ? nil
            : PortableData.LegadoAuthData(states: legadoAuthStates, cookies: nil)

        // Music (favorites, recents, playlists, NAS, account logins/cookies, LX & MusicFree custom sources)
        let musicStore = MusicStore.shared
        let lxStore = LXMusicSourceStore.shared
        let mfStore = MusicFreePluginStore.shared
        let musicData = PortableData.MusicData(
            favorites: musicStore.favorites.map(toPortableTrack),
            recents: musicStore.recents.map(toPortableTrack),
            playlists: musicStore.playlists.map { pl in
                PortableData.MusicPlaylistItem(
                    id: pl.id, name: pl.name, subtitle: pl.subtitle,
                    createdAtMs: Int64((pl.createdAt.timeIntervalSince1970 * 1000.0).rounded()),
                    coverURL: pl.coverURL, tracks: pl.tracks.map(toPortableTrack)
                )
            },
            nasConfigs: musicStore.nasConfigs.map { n in
                PortableData.MusicNASItem(
                    id: n.id, kind: n.kind.rawValue, name: n.name,
                    serverURL: n.serverURL, username: n.username, password: "", enabled: n.enabled
                )
            },
            sources: musicStore.sourcePrefs.map { s in
                PortableData.MusicSourceItem(
                    id: s.id, kind: s.kind.rawValue, enabled: s.enabled,
                    customCookie: nil, accountNickname: s.accountNickname, accountAvatarURL: s.accountAvatarURL,
                    updatedAtMs: musicStore.syncMeta.sourceUpdatedAt[s.kind.rawValue],
                    loggedOutAtMs: musicStore.syncMeta.sourceLoggedOutAt[s.kind.rawValue]
                )
            },
            syncMeta: musicStore.syncMeta,
            lxSources: lxStore.sources.map { lx in
                PortableData.LXSourceItem(
                    id: lx.id, name: lx.name, description: lx.description, version: lx.version,
                    author: lx.author, homepage: lx.homepage, sourceURL: lx.sourceURL,
                    script: lx.script, enabled: lx.enabled, sources: lx.sources,
                    addedAtMs: Int64((lx.addedAt.timeIntervalSince1970 * 1000.0).rounded())
                )
            },
            preferLXSource: lxStore.preferLXSource,
            musicFreePlugins: mfStore.plugins.isEmpty ? nil : mfStore.plugins.map { mf in
                PortableData.MusicFreePluginItem(
                    id: mf.id, name: mf.name, version: mf.version, author: mf.author,
                    srcUrl: mf.srcUrl, sourceURL: mf.sourceURL, script: mf.script, enabled: mf.enabled,
                    capabilities: mf.capabilities, supportedSearchType: mf.supportedSearchType,
                    addedAtMs: Int64((mf.addedAt.timeIntervalSince1970 * 1000.0).rounded())
                )
            },
            musicFreeSubscriptions: mfStore.subscriptions.isEmpty ? nil : mfStore.subscriptions.map { sub in
                PortableData.MusicFreeSubItem(
                    id: sub.id, url: sub.url, name: sub.name,
                    updatedAtMs: Int64((sub.updatedAt.timeIntervalSince1970 * 1000.0).rounded()),
                    pluginCount: sub.pluginCount
                )
            }
        )

        // Content filter
        let cf = ContentFilterStore.shared
        let cfData: PortableData.ContentFilterData? = cf.updatedAtMs > 0
            ? PortableData.ContentFilterData(cjk: cf.cjk, latin: cf.latin, nonConsent: cf.nonConsent, updatedAtMs: cf.updatedAtMs)
            : nil

        // 外观与字号（强调色 / 全局字号 / 局部角色覆盖）
        let appearanceData = PortableData.AppearanceData(
            accent: AppAccentStore.shared.selectedID,
            accentCustom: AppAccentStore.shared.customHex,
            accentColors: AppAccentStore.shared.customColors,
            textScale: Double(AppTextStore.shared.scaleValue),
            fontRoles: "", // 角色字体覆盖已删（收敛批5）；空串让旧版恢复时清存量
            fontSelectedFamily: AppFontStore.shared.selectedID,
            fontFamilies: AppFontStore.shared.families.map(\.id),
            fontColorLight: AppTextStore.shared.fontColorLightHex ?? "",
            fontColorDark: AppTextStore.shared.fontColorDarkHex ?? "",
            cardOpacity: AppBackgroundStore.shared.cardOpacity,
            showHomeContinue: AppThemeStore.shared.showHomeContinue,
            showProfileContinue: AppThemeStore.shared.showProfileContinue,
            showHomeHistory: AppThemeStore.shared.showHomeHistory,
            showHomeFavorites: AppThemeStore.shared.showHomeFavorites,
            visualTheme: AppThemeStore.shared.visualTheme.rawValue
        )

        // Generic plugin login account profiles
        let rawAcct = PluginAccountManager.shared.profiles
        let acctMap: [String: PortableData.PluginAccountItem]? = rawAcct.isEmpty ? nil : Dictionary(uniqueKeysWithValues: rawAcct.map { k, v in
            (k, PortableData.PluginAccountItem(id: v.id, nickname: v.nickname, avatarURL: v.avatarUrl, subtitle: v.subtitle))
        })

        // Home ordering, folded sources & feature tab switches
        let gate = SourceGate.shared
        let homePrefs = PortableData.HomePrefs(
            // 排序、隐藏、别名、置顶为空时也导出空值，「恢复默认」才能经三方合并同步到其他设备。
            homeOrder: gate.homeOrder,
            homeHidden: gate.homeHidden.sorted(),
            homeFolders: gate.homeFolders.isEmpty ? nil : gate.homeFolders.map {
                PortableData.HomeFolderItem(id: $0.id, name: $0.name, icon: $0.icon, sourceKeys: $0.sourceKeys, lastActiveKey: $0.lastActiveKey, locked: $0.locked)
            },
            homeAliases: gate.homeAliases,
            bottomTabOrder: gate.bottomTabOrder,
            bottomTabLabels: gate.bottomTabLabels,
            bottomTabHidden: gate.bottomTabHidden,
            pinnedSearchSources: gate.pinnedSearchSources,
            showChannelsTab: gate.showChannelsTab,
            showMangaTab: gate.showMangaTab,
            // 旧字段只为降级回旧版时显隐不丢而派生导出，本机不再读它做真相源。
            showNovelTab: !gate.bottomTabHidden.contains("novel"),
            showMusicTab: !gate.bottomTabHidden.contains("music"),
            showTVBoxTab: nil,
            enableCMS: nil,
            adultChannels: gate.adultChannels,
            adultManga: gate.adultManga
        )

        return PortableData(
            progress: progs,
            progressMeta: lib.progressMeta,
            favorites: favs,
            favoritesMeta: lib.favoritesMeta,
            searchHistory: lib.searchHistory,
            searchHistoryMeta: lib.searchHistoryMeta,
            cmsSites: nil,
            pluginSubscriptions: pluginSubs,
            pluginBundles: bundles,
            tgChannels: tgs,
            mangaFavorites: mangaStore.favorites,
            mangaProgress: mangaProg,
            mangaFavMeta: mangaStore.favMeta,
            mangaProgressMeta: mangaStore.progressMeta,
            novelBooks: novelBooks,
            novelProgress: novelProg,
            novelMeta: novelStore.shelfMeta,
            legadoReplaceRulesJson: replaceRulesJson,
            legadoAuth: legadoAuth,
            music: musicData,
            hongguoAccount: hongguoAccount,
            contentFilter: cfData,
            appearance: appearanceData,
            pluginAccounts: acctMap,
            homePrefs: homePrefs,
            // 导出持久化的黄果开关（与 Android「显示成人片源」对应），不混入本次会话的面容解锁状态。
            adultUnlocked: gate.huangguo,
            adStripEnabled: HLSAdFilter.enabled,
            achievements: AchievementCenter.shared.exportArchive(),
            profile: PortableData.ProfileData(
                nickname: LocalProfileStore.shared.nickname,
                signature: LocalProfileStore.shared.signature,
                avatarShape: LocalProfileStore.shared.avatarShape.rawValue,
                avatarFrame: LocalProfileStore.shared.avatarFrame.rawValue,
                avatarFrameCustomPNG: LocalProfileStore.shared.customFrameBackupData,
                avatarSourceJPEG: LocalProfileStore.shared.avatarSourceBackupData,
                avatarCropScale: Double(LocalProfileStore.shared.avatarCrop.scale),
                avatarCropX: Double(LocalProfileStore.shared.avatarCrop.centerX),
                avatarCropY: Double(LocalProfileStore.shared.avatarCrop.centerY),
                birthday: LocalProfileStore.shared.birthdayText,
                mbti: LocalProfileStore.shared.mbti,
                showDays: nil, // 孤儿设置已删（收敛批5）；字段保留兼容旧备份解码
                showStreak: LocalProfileStore.shared.showStreak,
                showBirthdayDate: LocalProfileStore.shared.showBirthdayDate,
                showZodiac: LocalProfileStore.shared.showZodiac,
                showMBTI: LocalProfileStore.shared.showMBTI,
                showBadgeRow: LocalProfileStore.shared.showBadgeRow,
                memberEnabled: LocalProfileStore.shared.memberEnabled,
                memberText: LocalProfileStore.shared.memberText,
                memberIcon: LocalProfileStore.shared.memberIcon.rawValue,
                memberColor: LocalProfileStore.shared.memberColor.rawValue
            )
        )
    }

    @MainActor
    private static func applyPortable(_ portable: PortableData) {
        let d = UserDefaults.standard

        // 0. 成就徽章：并入还原，避免换机丢徽章
        if let archive = portable.achievements {
            AchievementCenter.shared.importArchive(archive)
        }
        // 0b. 本机账号展示信息（昵称 / 个性签名 / 头像形状 / 头像框 / 头像源图与裁剪参数）
        if let profile = portable.profile {
            if let name = profile.nickname, !name.isEmpty { LocalProfileStore.shared.rename(name) }
            if let sig = profile.signature { LocalProfileStore.shared.setSignature(sig) }
            if profile.avatarShape != nil {
                // sanitized 做旧值映射：花朵/菱形→圆角方形，爱心形/未知→圆形；
                // setAvatarShape 顺带按新形状重渲染本机头像（备份无源图时也不缺角）。
                LocalProfileStore.shared.setAvatarShape(AvatarShape.sanitized(profile.avatarShape))
            }
            // 自定义框图先恢复、再设选择：备份选了自定义才选中，只带了图不强切。
            if let frameData = profile.avatarFrameCustomPNG, !frameData.isEmpty {
                LocalProfileStore.shared.restoreCustomFrame(data: frameData)
            }
            if profile.avatarFrame != nil {
                let restored = AvatarFrame.sanitized(
                    profile.avatarFrame, shape: LocalProfileStore.shared.avatarShape)
                // 备份选自定义但图没跟过来（旧备份/图损坏）时回落无边框，不留空框。
                LocalProfileStore.shared.avatarFrame =
                    (restored == .custom && LocalProfileStore.shared.customFrameImage == nil) ? .none : restored
            }
            // 生日 / MBTI / 显示开关：旧备份没有这些字段时保持本机现值。
            if let birthday = profile.birthday {
                LocalProfileStore.shared.birthdayText = LocalProfileStore.dayFormatter.date(from: birthday) == nil ? nil : birthday
            }
            if let mbti = profile.mbti {
                LocalProfileStore.shared.mbti = LocalProfileStore.mbtiTypes.contains(mbti) ? mbti : nil
            }
            // profile.showDays 为已删孤儿设置，旧备份带了也忽略。
            if let value = profile.showStreak { LocalProfileStore.shared.showStreak = value }
            // 旧备份只有合并的「生日 / 星座 / MBTI」开关：按它铺到三个独立开关上。
            if let legacy = profile.showTraits {
                LocalProfileStore.shared.showBirthdayDate = profile.showBirthdayDate ?? legacy
                LocalProfileStore.shared.showZodiac = profile.showZodiac ?? legacy
                LocalProfileStore.shared.showMBTI = profile.showMBTI ?? legacy
            } else {
                if let value = profile.showBirthdayDate { LocalProfileStore.shared.showBirthdayDate = value }
                if let value = profile.showZodiac { LocalProfileStore.shared.showZodiac = value }
                if let value = profile.showMBTI { LocalProfileStore.shared.showMBTI = value }
            }
            if let value = profile.showBadgeRow { LocalProfileStore.shared.showBadgeRow = value }
            if let value = profile.memberEnabled { LocalProfileStore.shared.memberEnabled = value }
            if let value = profile.memberText {
                LocalProfileStore.shared.memberText = String(value.prefix(LocalProfileStore.memberTextLimit))
            }
            if let value = profile.memberIcon, let icon = MemberBadgeIcon(rawValue: value) {
                LocalProfileStore.shared.memberIcon = icon
            }
            if let value = profile.memberColor, let color = MemberBadgeColor(rawValue: value) {
                LocalProfileStore.shared.memberColor = color
            }
            // 源图 + 归一化参数重新渲染：还原后打开弹窗仍可改形状、调裁剪，而不是只剩一张裁好的小图。
            if let data = profile.avatarSourceJPEG, !data.isEmpty {
                let crop = AvatarCropParams(
                    scale: CGFloat(profile.avatarCropScale ?? Double(AvatarCropParams.defaultScale)),
                    centerX: CGFloat(profile.avatarCropX ?? 0.5),
                    centerY: CGFloat(profile.avatarCropY ?? 0.5)
                )
                LocalProfileStore.shared.restoreAvatar(
                    sourceData: data,
                    crop: crop,
                    shape: LocalProfileStore.shared.avatarShape,
                    frame: LocalProfileStore.shared.avatarFrame
                )
            }
        }

        // 1. Watch progress + LWW deletion tombstones
        let incProgs = portable.progress ?? []
        let incProgMeta = portable.progressMeta ?? WatchHistoryMeta()
        if !incProgs.isEmpty || incProgMeta.clearedAt > 0 || !incProgMeta.deleted.isEmpty {
            let curMap = SafeStoreCodec.decodeDictionary(WatchProgress.self, defaultsKey: "stv.progress", defaults: d) ?? [:]
            let curMeta = SafeStoreCodec.decode(WatchHistoryMeta.self, defaultsKey: "stv.progressMeta", defaults: d) ?? WatchHistoryMeta()
            var incMap: [String: WatchProgress] = [:]
            for p in incProgs {
                let (src, sid) = parsePortableSid(p.sid)
                let series = HGSeries(source: src, seriesId: sid, title: p.title, cover: p.cover)
                let wp = WatchProgress(series: series, episodeIndex: p.epIndex, episodeNumber: p.ep, seconds: p.sec, duration: p.dur, updatedAt: Date(timeIntervalSince1970: Double(p.updatedAtMs) / 1000.0))
                if let prev = incMap[series.id], prev.updatedAt > wp.updatedAt { continue }
                incMap[series.id] = wp
            }
            let (merged, mergedMeta) = LibraryStore.mergeWatchHistory(
                localItems: curMap,
                localMeta: curMeta,
                incomingItems: incMap,
                incomingMeta: incProgMeta
            )
            writeJSONDefaultIfChanged(merged, current: curMap, key: "stv.progress", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.progressMeta", into: d)
        }

        // 2. Favorites + LWW deletion tombstones
        let incFavs = portable.favorites ?? []
        var incFavMeta = portable.favoritesMeta ?? FavoritesMeta()
        if !incFavs.isEmpty || incFavMeta.clearedAt > 0 || !incFavMeta.deleted.isEmpty {
            let cur = SafeStoreCodec.decodeArray(HGSeries.self, defaultsKey: "stv.favorites", defaults: d) ?? []
            let curMeta = SafeStoreCodec.decode(FavoritesMeta.self, defaultsKey: "stv.favoritesMeta", defaults: d) ?? FavoritesMeta()
            let incomingSeries = incFavs.sorted { $0.updatedAtMs > $1.updatedAtMs }.map { f -> HGSeries in
                let (src, sid) = parsePortableSid(f.sid)
                let series = HGSeries(source: src, seriesId: sid, title: f.title, cover: f.cover)
                let ck = LibraryStore.portableSid(for: series)
                if f.updatedAtMs > (incFavMeta.added[ck] ?? 0) { incFavMeta.added[ck] = f.updatedAtMs }
                return series
            }
            let (merged, mergedMeta) = LibraryStore.mergeFavorites(
                localItems: cur,
                localMeta: curMeta,
                incomingItems: incomingSeries,
                incomingMeta: incFavMeta
            )
            writeJSONDefaultIfChanged(merged, current: cur, key: "stv.favorites", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.favoritesMeta", into: d)
        }

        // 3. Search history + tombstones
        let incSearch = portable.searchHistory ?? []
        let incSearchMeta = portable.searchHistoryMeta ?? SearchHistoryMeta()
        if !incSearch.isEmpty || incSearchMeta.clearedAt > 0 || !incSearchMeta.deleted.isEmpty {
            let cur = SafeStoreCodec.decodeArray(String.self, defaultsKey: "stv.searchHistory", defaults: d) ?? []
            let curMeta = SafeStoreCodec.decode(SearchHistoryMeta.self, defaultsKey: "stv.searchHistoryMeta", defaults: d) ?? SearchHistoryMeta()
            let (merged, mergedMeta) = LibraryStore.mergeSearchHistory(
                localItems: cur,
                localMeta: curMeta,
                incomingItems: incSearch,
                incomingMeta: incSearchMeta,
                limit: 10
            )
            writeJSONDefaultIfChanged(merged, current: cur, key: "stv.searchHistory", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.searchHistoryMeta", into: d)
        }

        // 4. Plugin subscriptions (legacy cmsSites field is silently ignored)
        if let incSubs = portable.pluginSubscriptions, !incSubs.isEmpty {
            let cur = SafeStoreCodec.decodeArray(PluginSubscription.self, defaultsKey: "stv.plugins.subscriptions", defaults: d) ?? []
            let mapped = incSubs.filter { !$0.url.isEmpty }.map { PluginSubscription(url: $0.url, name: $0.name ?? "") }
            let merged = upsertByID(mapped, into: cur, id: \.url) { local, inc in
                var sub = local
                if !inc.name.isEmpty { sub.name = inc.name }
                return sub
            }
            writeJSONDefaultIfChanged(merged, current: cur, key: "stv.plugins.subscriptions", into: d)
        }

        // 5. TG channels
        if let incTgs = portable.tgChannels, !incTgs.isEmpty {
            let cur = SafeStoreCodec.decodeArray(TGChannel.self, defaultsKey: "stv.tg.channels", defaults: d) ?? []
            let mapped = incTgs.map { TGChannel(username: $0.username, title: $0.title ?? "", isAdult: $0.isAdult ?? false) }
            let merged = upsertByID(mapped, into: cur, id: \.id) { local, inc in
                var channel = local
                if !inc.title.isEmpty { channel.title = inc.title }
                channel.isAdult = inc.isAdult
                return channel
            }
            writeJSONDefaultIfChanged(merged, current: cur, key: "stv.tg.channels", into: d)
        }

        // 6. Manga favorites (with tombstones) & reading progress
        let incMangaFavs = portable.mangaFavorites ?? []
        let incMangaMeta = portable.mangaFavMeta ?? MangaFavMeta()
        if !incMangaFavs.isEmpty || !incMangaMeta.deleted.isEmpty {
            let curFavs = SafeStoreCodec.decodeArray(MangaItem.self, defaultsKey: "stv.manga.favorites", defaults: d) ?? []
            let curMeta = SafeStoreCodec.decode(MangaFavMeta.self, defaultsKey: "stv.manga.favMeta", defaults: d) ?? MangaFavMeta()
            let (merged, mergedMeta) = MangaStore.mergeFavorites(localItems: curFavs, localMeta: curMeta, incomingItems: incMangaFavs, incomingMeta: incMangaMeta)
            writeJSONDefaultIfChanged(merged, current: curFavs, key: "stv.manga.favorites", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.manga.favMeta", into: d)
        }
        let incMangaProg = portable.mangaProgress ?? []
        let incMangaProgMeta = portable.mangaProgressMeta ?? MangaProgressMeta()
        if !incMangaProg.isEmpty || !incMangaProgMeta.deleted.isEmpty {
            let curMap = SafeStoreCodec.decodeDictionary(MangaProgress.self, defaultsKey: "stv.manga.progress", defaults: d) ?? [:]
            let curMeta = SafeStoreCodec.decode(MangaProgressMeta.self, defaultsKey: "stv.manga.progressMeta", defaults: d) ?? MangaProgressMeta()
            var incMap: [String: MangaProgress] = [:]
            for p in incMangaProg {
                incMap[p.item.id] = MangaProgress(
                    item: p.item,
                    chapterId: p.chapterId,
                    chapterTitle: p.chapterTitle,
                    chapterIndex: p.chapterIndex ?? 0,
                    page: p.page,
                    pageCount: p.pages,
                    updatedAt: Date(timeIntervalSince1970: Double(p.updatedAtMs) / 1000.0),
                    chapterCount: p.chapterCount
                )
            }
            let (merged, mergedMeta) = MangaStore.mergeProgress(local: curMap, localMeta: curMeta, incoming: incMap, incomingMeta: incMangaProgMeta)
            writeJSONDefaultIfChanged(merged, current: curMap, key: "stv.manga.progress", into: d)
            writeJSONDefaultIfChanged(mergedMeta, current: curMeta, key: "stv.manga.progressMeta", into: d)
        }

        // 7. Novels: shelf books + per-book reading progress + readTime + deletion tombstones
        let incNovelBooks = portable.novelBooks ?? []
        let incNovelProg = portable.novelProgress ?? []
        let incNovelMeta = portable.novelMeta ?? NovelShelfMeta()
        if !incNovelBooks.isEmpty || !incNovelProg.isEmpty || !incNovelMeta.deletedBooks.isEmpty {
            let curBooks = SafeStoreCodec.decodeArray(NovelBook.self, defaultsKey: "stv.novel.books", defaults: d) ?? []
            let curProg = SafeStoreCodec.decodeDictionary(NovelProgress.self, defaultsKey: "stv.novel.progress", defaults: d) ?? [:]
            let curTime = (d.dictionary(forKey: "stv.novel.readTime") as? [String: Double]) ?? [:]
            let curMeta = SafeStoreCodec.decode(NovelShelfMeta.self, defaultsKey: "stv.novel.meta", defaults: d) ?? NovelShelfMeta()

            var keyToExistingId: [String: String] = [:]
            for b in curBooks { keyToExistingId[NovelStore.canonicalKey(for: b)] = b.id }

            var mappedBooks: [NovelBook] = []
            var keyToIncomingId: [String: String] = [:]
            for nb in incNovelBooks {
                let targetId = keyToExistingId[nb.key] ?? nb.id ?? UUID().uuidString
                keyToIncomingId[nb.key] = targetId
                let isWeb = !(nb.sourceURL ?? "").isEmpty && !(nb.bookURL ?? "").isEmpty
                if !isWeb && keyToExistingId[nb.key] == nil {
                    // Only import local book metadata if its text file exists on disk.
                    let localFile = NovelStore.dir(targetId).appendingPathComponent("book.txt")
                    if !FileManager.default.fileExists(atPath: localFile.path) { continue }
                }
                let chList: [NovelChapter] = (nb.chapters ?? []).enumerated().map { idx, ch in
                    NovelChapter(title: ch.title, start: idx * 1000, end: (idx + 1) * 1000)
                }
                var b = NovelBook(
                    id: targetId,
                    title: nb.title,
                    author: nb.author,
                    format: nb.format ?? (isWeb ? "web" : "txt"),
                    chapters: chList,
                    hasCover: false,
                    addedAt: Date(timeIntervalSince1970: Double(nb.addedAtMs) / 1000.0)
                )
                b.sourceURL = nb.sourceURL
                b.bookURL = nb.bookURL
                b.tocURL = nb.tocURL ?? nb.bookURL
                b.coverURL = nb.coverURL
                b.chapterURLs = nb.chapters?.map(\.url)
                mappedBooks.append(b)
            }
            var mappedProg: [String: NovelProgress] = [:]
            var mappedTime: [String: Double] = [:]
            for np in incNovelProg {
                guard let targetId = keyToExistingId[np.key] ?? keyToIncomingId[np.key] else { continue }
                mappedProg[targetId] = NovelProgress(
                    chapter: max(0, np.chapter),
                    offset: max(0, np.offset),
                    updatedAt: Date(timeIntervalSince1970: Double(np.updatedAtMs) / 1000.0)
                )
                if let sec = np.readTimeSec, sec > 0 {
                    mappedTime[targetId] = max(mappedTime[targetId] ?? 0, sec)
                }
            }
            let merged = NovelStore.mergeState(
                localBooks: curBooks,
                localProgress: curProg,
                localReadTime: curTime,
                localMeta: curMeta,
                incomingBooks: mappedBooks,
                incomingProgress: mappedProg,
                incomingReadTime: mappedTime,
                incomingMeta: incNovelMeta
            )
            writeJSONDefaultIfChanged(merged.books, current: curBooks, key: "stv.novel.books", into: d)
            writeJSONDefaultIfChanged(merged.progress, current: curProg, key: "stv.novel.progress", into: d)
            writeFoundationDefaultIfChanged(merged.readTime, current: curTime, key: "stv.novel.readTime", into: d)
            writeJSONDefaultIfChanged(merged.meta, current: curMeta, key: "stv.novel.meta", into: d)
        }

        // 8. Legado replace rules & source login auth/cookies
        if let rrJson = portable.legadoReplaceRulesJson, !rrJson.isEmpty {
            _ = try? LegadoReplaceStore.shared.importJSON(rrJson)
        }
        if let auth = portable.legadoAuth {
            if let states = auth.states, !states.isEmpty {
                var mapped: [String: [String: String]] = [:]
                for (src, st) in states {
                    var m: [String: String] = [:]
                    if let v = st.loginInfo, !v.isEmpty { m["loginInfo"] = v }
                    if let v = st.loginHeader, !v.isEmpty { m["loginHeader"] = v }
                    if let v = st.webLogin, !v.isEmpty { m["webLogin"] = v }
                    if let v = st.updatedAtMs, v > 0 { m["_updatedAtMs"] = String(v) }
                    if let v = st.loggedOutAtMs, v > 0 { m["_loggedOutAtMs"] = String(v) }
                    mapped[src] = m
                }
                LegadoSourceState.mergeAll(mapped)
            }
            if let cookies = auth.cookies, !cookies.isEmpty {
                let mapped = cookies.map { c in
                    LegadoCookies.Stored(
                        name: c.name, value: c.value, domain: c.domain, path: c.path, secure: c.secure,
                        expires: c.expiresMs.map { Double($0) / 1000.0 }
                    )
                }
                LegadoCookies.mergeStored(mapped)
            }
        }

        // 9. Music (recents, favorites, playlists, NAS, account logins/cookies, LX sources)
        if let music = portable.music {
            let curFavs = SafeStoreCodec.decodeArray(MusicTrack.self, defaultsKey: MusicStore.favoritesKey, defaults: d) ?? []
            let curRecs = SafeStoreCodec.decodeArray(MusicTrack.self, defaultsKey: MusicStore.recentsKey, defaults: d) ?? []
            let curPls = SafeStoreCodec.decodeArray(MusicPlaylist.self, defaultsKey: MusicStore.playlistsKey, defaults: d) ?? []
            let curNas = SafeStoreCodec.decodeArray(MusicNASConfig.self, defaultsKey: MusicStore.nasKey, defaults: d) ?? []
            let curSrcs = SafeStoreCodec.decodeArray(MusicSourcePref.self, defaultsKey: MusicStore.sourcesKey, defaults: d) ?? MusicStore.shared.sourcePrefs
            let curMeta = SafeStoreCodec.decode(MusicSyncMeta.self, defaultsKey: MusicStore.syncMetaKey, defaults: d) ?? MusicSyncMeta()

            let incFavs = (music.favorites ?? []).map(fromPortableTrack)
            let incRecs = (music.recents ?? []).map(fromPortableTrack)
            let incPls = (music.playlists ?? []).map { pl in
                MusicPlaylist(
                    id: pl.id, name: pl.name, subtitle: pl.subtitle,
                    createdAt: Date(timeIntervalSince1970: Double(pl.createdAtMs) / 1000.0),
                    tracks: pl.tracks.map(fromPortableTrack), coverURL: pl.coverURL
                )
            }
            let incNas = (music.nasConfigs ?? []).map { n in
                MusicNASConfig(
                    id: n.id, kind: MusicSourceKind(rawValue: n.kind.lowercased()) ?? .navidrome,
                    name: n.name, serverURL: n.serverURL, username: n.username, password: n.password, enabled: n.enabled
                )
            }
            var incMeta = music.syncMeta ?? MusicSyncMeta()
            let incSrcs = (music.sources ?? []).map { s -> MusicSourcePref in
                let kind = MusicSourceKind(rawValue: s.kind.lowercased()) ?? .netease
                if let u = s.updatedAtMs, u > (incMeta.sourceUpdatedAt[kind.rawValue] ?? 0) { incMeta.sourceUpdatedAt[kind.rawValue] = u }
                if let o = s.loggedOutAtMs, o > (incMeta.sourceLoggedOutAt[kind.rawValue] ?? 0) { incMeta.sourceLoggedOutAt[kind.rawValue] = o }
                return MusicSourcePref(
                    id: s.id, kind: kind, enabled: s.enabled,
                    customCookie: s.customCookie, accountNickname: s.accountNickname, accountAvatarURL: s.accountAvatarURL
                )
            }
            let merged = MusicStore.mergeState(
                localFavs: curFavs, localRecents: curRecs, localPlaylists: curPls, localNas: curNas, localSources: curSrcs, localMeta: curMeta,
                incomingFavs: incFavs, incomingRecents: incRecs, incomingPlaylists: incPls, incomingNas: incNas, incomingSources: incSrcs, incomingMeta: incMeta
            )
            writeJSONDefaultIfChanged(merged.favorites, current: curFavs, key: MusicStore.favoritesKey, into: d)
            writeJSONDefaultIfChanged(merged.recents, current: curRecs, key: MusicStore.recentsKey, into: d)
            writeJSONDefaultIfChanged(merged.playlists, current: curPls, key: MusicStore.playlistsKey, into: d)
            writeJSONDefaultIfChanged(merged.nas, current: curNas, key: MusicStore.nasKey, into: d)
            writeJSONDefaultIfChanged(merged.sources, current: curSrcs, key: MusicStore.sourcesKey, into: d)
            writeJSONDefaultIfChanged(merged.meta, current: curMeta, key: MusicStore.syncMetaKey, into: d)

            let lxStore = LXMusicSourceStore.shared
            if let lxList = music.lxSources {
                let mappedLx = lxList.map { lx in
                    LXMusicSourceConfig(
                        id: lx.id, name: lx.name, description: lx.description ?? "", version: lx.version ?? "1.0.0",
                        author: lx.author ?? "", homepage: lx.homepage ?? "", sourceURL: lx.sourceURL,
                        script: lx.script, enabled: lx.enabled, sources: lx.sources ?? [:],
                        addedAt: Date(timeIntervalSince1970: Double(lx.addedAtMs) / 1000.0), lastError: nil
                    )
                }
                let preferChanged = music.preferLXSource != nil && music.preferLXSource != lxStore.preferLXSource
                if mappedLx != lxStore.sources || preferChanged {
                    lxStore.mergeFromSync(mappedLx, prefer: music.preferLXSource)
                }
            } else if let prefer = music.preferLXSource, prefer != lxStore.preferLXSource {
                lxStore.mergeFromSync([], prefer: prefer)
            }
            let mappedMF = (music.musicFreePlugins ?? []).map { mf in
                MusicFreePluginConfig(
                    id: mf.id, name: mf.name, version: mf.version ?? "1.0.0", author: mf.author ?? "",
                    srcUrl: mf.srcUrl, sourceURL: mf.sourceURL, script: mf.script, enabled: mf.enabled,
                    capabilities: mf.capabilities ?? [], supportedSearchType: mf.supportedSearchType ?? ["music"],
                    addedAt: Date(timeIntervalSince1970: Double(mf.addedAtMs) / 1000.0), lastError: nil
                )
            }
            let mappedMFSubs = (music.musicFreeSubscriptions ?? []).map { sub in
                MusicFreeSubscription(
                    id: sub.id, url: sub.url, name: sub.name,
                    updatedAt: Date(timeIntervalSince1970: Double(sub.updatedAtMs) / 1000.0),
                    pluginCount: sub.pluginCount ?? 0
                )
            }
            if !mappedMF.isEmpty || !mappedMFSubs.isEmpty {
                MusicFreePluginStore.shared.mergeFromSync(mappedMF, subscriptions: mappedMFSubs)
            }
        }

        // 10. Content filter word lists (LWW)
        if let cf = portable.contentFilter {
            ContentFilterStore.shared.mergeFromSync(cjk: cf.cjk, latin: cf.latin, nonConsent: cf.nonConsent, updatedAtMs: cf.updatedAtMs)
        }

        // 10.5 外观与字号
        if let ap = portable.appearance {
            let d = UserDefaults.standard
            if let accent = ap.accent {
                writeFoundationDefaultIfChanged(accent,
                                                current: d.string(forKey: AppAccentStore.selectedKey) ?? "",
                                                key: AppAccentStore.selectedKey, into: d)
            }
            if let custom = ap.accentCustom {
                writeFoundationDefaultIfChanged(custom,
                                                current: d.string(forKey: AppAccentStore.customKey) ?? "",
                                                key: AppAccentStore.customKey, into: d)
            }
            if let colors = ap.accentColors {
                let current = d.stringArray(forKey: AppAccentStore.colorsKey) ?? []
                if current != colors { d.set(colors, forKey: AppAccentStore.colorsKey) }
            }
            if let scale = ap.textScale, (d.object(forKey: AppTextStore.scaleKey) as? Double) != scale {
                d.set(scale, forKey: AppTextStore.scaleKey)
            }
            // 角色字体覆盖已删（收敛批5）：旧备份的 fontRoles 不再恢复，清掉本机残留键。
            if ap.fontRoles != nil {
                d.removeObject(forKey: "stv.text.roles")
            }
            // 自定义字体：备份只有族名没有文件。本机已导入同族就恢复选中；
            // 没有则保持本机现值，缺失族名进 RestoreSummary 提示重新导入。
            if let selected = ap.fontSelectedFamily,
               AppFontStore.shared.families.contains(where: { $0.id == selected }) {
                AppFontStore.shared.select(selected)
            }
            // 页面显示开关：同上，缺字段保持本机现值。旧备份的继续观看是首页+我的页共用值，
            // 无我的页字段时同步到我的页，还原旧版两处一致的显示。
            if let value = ap.showHomeContinue,
               d.object(forKey: AppThemeStore.showContinueKey) as? Bool != value {
                d.set(value, forKey: AppThemeStore.showContinueKey)
            }
            if let value = ap.showProfileContinue ?? ap.showHomeContinue,
               d.object(forKey: AppThemeStore.showProfileContinueKey) as? Bool != value {
                d.set(value, forKey: AppThemeStore.showProfileContinueKey)
            }
            if let value = ap.showHomeHistory,
               d.object(forKey: AppThemeStore.showHistoryKey) as? Bool != value {
                d.set(value, forKey: AppThemeStore.showHistoryKey)
            }
            if let value = ap.showHomeFavorites,
               d.object(forKey: AppThemeStore.showFavoritesKey) as? Bool != value {
                d.set(value, forKey: AppThemeStore.showFavoritesKey)
            }
            // 视觉主题：直接落盘后由 reloadFromDefaults 生效；高亮色由备份自己的 accent 字段还原，
            // 不走 setDoodleGold 的主题包联动，避免覆盖备份里的高亮选择。
            if let value = ap.visualTheme, AppVisualTheme(rawValue: value) != nil,
               d.string(forKey: AppThemeStore.visualKey) != value {
                d.set(value, forKey: AppThemeStore.visualKey)
            }
            AppThemeStore.shared.reloadFromDefaults()
            // 自定义字体颜色（浅/深两套）：空字符串表示跟随主题，清掉本机对应颜色。
            if let hex = ap.fontColorLight {
                if hex.isEmpty {
                    d.removeObject(forKey: AppTextStore.fontColorLightKey)
                } else if d.string(forKey: AppTextStore.fontColorLightKey) != hex {
                    d.set(hex, forKey: AppTextStore.fontColorLightKey)
                }
            }
            if let hex = ap.fontColorDark {
                if hex.isEmpty {
                    d.removeObject(forKey: AppTextStore.fontColorDarkKey)
                } else if d.string(forKey: AppTextStore.fontColorDarkKey) != hex {
                    d.set(hex, forKey: AppTextStore.fontColorDarkKey)
                }
            }
            // 卡片透明度：夹到合法区间再落盘。
            if let value = ap.cardOpacity {
                let v = min(max(value, 0.25), 1)
                if (d.object(forKey: AppBackgroundStore.cardOpacityKey) as? Double) != v {
                    d.set(v, forKey: AppBackgroundStore.cardOpacityKey)
                }
                AppBackgroundStore.shared.reloadFromDefaults()
            }
            AppAccentStore.shared.reloadFromDefaults()
            AppTextStore.shared.reloadFromDefaults()
        }

        // 11. Plugin bundles (merge cleanly — NEVER wipe existing settings/extraDomains/exported/publicKey/learnedUA!)
        if let incBundles = portable.pluginBundles, !incBundles.isEmpty {
            let fm = FileManager.default
            let sortedEncoder = JSONEncoder()
            sortedEncoder.outputFormatting = [.sortedKeys]
            let pluginsRoot = PluginPaths.root
            let indexURL = pluginsRoot.appendingPathComponent("index.json")
            var installed = SafeStoreCodec.decodeArray(InstalledPlugin.self, from: try? Data(contentsOf: indexURL), label: "plugins.index") ?? []
            var changed = false
            for item in incBundles {
                guard let bData = item.bundleText.data(using: .utf8),
                      let bundle = try? JSONDecoder().decode(PluginBundle.self, from: bData),
                      let js = bundle.files[bundle.manifest.entry] else { continue }
                let pid = bundle.manifest.id
                guard isSafeSingleName(pid), isSafeSingleName(bundle.manifest.entry),
                      bundle.manifest.problems().isEmpty, bundle.files.count == 1 else { continue }
                let idx = installed.firstIndex(where: { $0.id == pid })
                // 与手动安装同一套校验：哈希/签名/钉钥不过就跳过，不覆盖本机版本。
                guard let verified = try? PluginSignature.verify(
                    manifest: bundle.manifest, entryData: Data(js.utf8),
                    pinnedPublicKey: idx.map { installed[$0].publicKey } ?? nil) else { continue }
                let dir = pluginsRoot.appendingPathComponent(pid, isDirectory: true)
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let jsData = Data(js.utf8)
                let entryURL = dir.appendingPathComponent(bundle.manifest.entry)
                if (try? Data(contentsOf: entryURL)) != jsData {
                    try? jsData.write(to: entryURL, options: .atomic)
                }
                let manifestURL = dir.appendingPathComponent("manifest.json")
                let manifestChanged = idx.map { installed[$0].manifest != bundle.manifest } ?? true
                if (!fm.fileExists(atPath: manifestURL.path) || manifestChanged),
                   let mData = try? sortedEncoder.encode(bundle.manifest) {
                    try? mData.write(to: manifestURL, options: .atomic)
                }
                // storage/cookies 不进备份，恢复也不写：本机已有登录与存储原样保留。
                if let idx {
                    let prev = installed[idx]
                    var rec = prev
                    rec.manifest = bundle.manifest
                    rec.enabled = item.enabled ?? rec.enabled
                    rec.fileHashes = verified.fileHashes
                    rec.publicKey = verified.publicKey ?? prev.publicKey
                    if let org = item.origin, !org.isEmpty { rec.origin = org }
                    if let incSettings = item.settings {
                        // 直接赋值，只保留本机的 secret/secure 设置（它们不进 portable）。
                        let secretKeys = Set((bundle.manifest.settings ?? [])
                            .filter { $0.type == "secret" || $0.secure == true }.map(\.key))
                        let safeInc = incSettings.filter { !secretKeys.contains($0.key) }
                        rec.settings = rec.settings.filter { secretKeys.contains($0.key) }.merging(safeInc) { _, inc in inc }
                    }
                    if let incDomains = item.extraDomains {
                        rec.extraDomains = incDomains
                    }
                    if rec != prev {
                        installed[idx] = rec
                        changed = true
                    }
                } else {
                    var rec = InstalledPlugin(
                        manifest: bundle.manifest,
                        enabled: item.enabled ?? true,
                        fileHashes: verified.fileHashes,
                        publicKey: verified.publicKey,
                        origin: item.origin ?? "同步"
                    )
                    if let incSettings = item.settings {
                        let secretKeys = Set((bundle.manifest.settings ?? [])
                            .filter { $0.type == "secret" || $0.secure == true }.map(\.key))
                        rec.settings = incSettings.filter { !secretKeys.contains($0.key) }
                    }
                    if let incDomains = item.extraDomains { rec.extraDomains = incDomains }
                    installed.append(rec)
                    changed = true
                }
            }
            if changed, let out = try? sortedEncoder.encode(installed) {
                try? out.write(to: indexURL, options: .atomic)
            }
        }

        // 12. Generic plugin account profiles
        if let accts = portable.pluginAccounts, !accts.isEmpty {
            let curMap = SafeStoreCodec.decodeDictionary(PluginAccountProfile.self, defaultsKey: "stv.plugin.account.profiles", defaults: d) ?? [:]
            var merged = curMap
            for (pid, item) in accts where !item.nickname.isEmpty {
                if merged[pid] == nil {
                    merged[pid] = PluginAccountProfile(id: item.id ?? "", nickname: item.nickname, avatarUrl: item.avatarURL ?? "", subtitle: item.subtitle ?? "")
                }
            }
            writeJSONDefaultIfChanged(merged, current: curMap, key: "stv.plugin.account.profiles", into: d)
        }

        // 13. Home layout & feature tab preferences
        let gate = SourceGate.shared
        if let hp = portable.homePrefs {
            if let incOrder = hp.homeOrder {
                writeFoundationDefaultIfChanged(incOrder, current: gate.homeOrder, key: "stv.home.sourceOrder", into: d)
            }
            if let incHidden = hp.homeHidden {
                let normalized = incHidden.map(SourceGate.normalizeHomeKey)
                if Set(normalized) != gate.homeHidden || (d.object(forKey: "stv.home.hiddenSources") != nil && (d.stringArray(forKey: "stv.home.hiddenSources") ?? []) != normalized) {
                    d.set(normalized, forKey: "stv.home.hiddenSources")
                }
            }
            if let incFolders = hp.homeFolders, !incFolders.isEmpty {
                let mapped = incFolders.map {
                    HomeFolder(
                        id: $0.id,
                        name: $0.name,
                        icon: $0.icon ?? "folder",
                        sourceKeys: $0.sourceKeys.map(SourceGate.normalizeHomeKey),
                        lastActiveKey: $0.lastActiveKey.map(SourceGate.normalizeHomeKey),
                        locked: $0.locked ?? false
                    )
                }
                writeJSONDefaultIfChanged(mapped, current: gate.homeFolders, key: "stv.home.folders", into: d)
            }
            if let incAliases = hp.homeAliases {
                var aliases: [String: String] = [:]
                for (k, v) in incAliases where !v.isEmpty {
                    aliases[SourceGate.normalizeHomeKey(k)] = v
                }
                writeFoundationDefaultIfChanged(aliases, current: gate.homeAliases, key: "stv.home.sourceAliases", into: d)
            }
            if let incBottomOrder = hp.bottomTabOrder {
                let cleanOrder = SourceGate.sanitizeBottomTabOrder(incBottomOrder)
                writeFoundationDefaultIfChanged(cleanOrder, current: gate.bottomTabOrder, key: SourceGate.bottomTabOrderKey, into: d)
            }
            if let incBottomLabels = hp.bottomTabLabels {
                let cleanLabels = SourceGate.sanitizeBottomTabLabels(incBottomLabels)
                writeFoundationDefaultIfChanged(cleanLabels, current: gate.bottomTabLabels, key: SourceGate.bottomTabLabelsKey, into: d)
            }
            if let incPinned = hp.pinnedSearchSources {
                writeFoundationDefaultIfChanged(incPinned, current: gate.pinnedSearchSources, key: "stv.search.pinnedSources", into: d)
            }
            if let v = hp.showChannelsTab { writeBoolDefaultIfChanged(v, current: gate.showChannelsTab, key: "stv.home.showChannels", into: d) }
            if let v = hp.showMangaTab { writeBoolDefaultIfChanged(v, current: gate.showMangaTab, key: "stv.home.showManga", into: d) }
            // 底栏显隐：新字段优先；旧备份只有 showNovel/MusicTab 时派生隐藏名单，
            // 写回唯一真相源并清旧键（SourceGate 迁移也会兜底）。
            if hp.bottomTabHidden != nil || hp.showNovelTab != nil || hp.showMusicTab != nil {
                var hidden = SourceGate.sanitizeBottomTabHidden(hp.bottomTabHidden ?? gate.bottomTabHidden)
                if hp.bottomTabHidden == nil {
                    if hp.showNovelTab == false, !hidden.contains("novel") { hidden.append("novel") }
                    if hp.showMusicTab == false, !hidden.contains("music") { hidden.append("music") }
                    hidden = SourceGate.sanitizeBottomTabHidden(hidden)
                }
                writeFoundationDefaultIfChanged(hidden, current: gate.bottomTabHidden, key: SourceGate.bottomTabHiddenKey, into: d)
                d.removeObject(forKey: "stv.home.showNovel")
                d.removeObject(forKey: "stv.home.showMusic")
            }
            if let v = hp.adultChannels { writeBoolDefaultIfChanged(v, current: gate.adultChannels, key: "stv.sources.adultChannels", into: d) }
            if let v = hp.adultManga { writeBoolDefaultIfChanged(v, current: gate.adultManga, key: "stv.sources.adultManga", into: d) }
        }

        if let v = portable.adultUnlocked {
            writeBoolDefaultIfChanged(v, current: gate.huangguo, key: "stv.sources.huangguo", into: d)
        }
        if let adStrip = portable.adStripEnabled, HLSAdFilter.enabled != adStrip {
            HLSAdFilter.enabled = adStrip
        }
    }

    private static func writeJSONDefaultIfChanged<T: Encodable>(_ value: T, current: T, key: String, into d: UserDefaults) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let nextData = try? enc.encode(value) else { return }
        if let existingData = d.data(forKey: key) {
            if let a = SyncValue(jsonData: existingData), let b = SyncValue(jsonData: nextData), SyncValue.same(a, b) {
                return
            }
            d.set(nextData, forKey: key)
            return
        }
        if let curData = try? enc.encode(current),
           let a = SyncValue(jsonData: curData),
           let b = SyncValue(jsonData: nextData),
           SyncValue.same(a, b) {
            return
        }
        d.set(nextData, forKey: key)
    }

    private static func writeFoundationDefaultIfChanged(_ value: Any, current: Any, key: String, into d: UserDefaults) {
        let nextVal = SyncValue(foundation: value)
        if let existing = d.object(forKey: key) {
            if SyncValue.same(SyncValue(foundation: existing), nextVal) { return }
            d.set(value, forKey: key)
            return
        }
        if SyncValue.same(SyncValue(foundation: current), nextVal) { return }
        d.set(value, forKey: key)
    }

    private static func writeBoolDefaultIfChanged(_ value: Bool, current: Bool, key: String, into d: UserDefaults) {
        if d.object(forKey: key) != nil {
            if d.bool(forKey: key) != value { d.set(value, forKey: key) }
            return
        }
        if value != current { d.set(value, forKey: key) }
    }
}

import SwiftUI
import PhotosUI
import UIKit

/// 本机账号：昵称、头像源图、归一化裁剪参数与成品图只存在这台设备
/// （Application Support/Avatars + UserDefaults）。头像源图与参数按需进 .idjbackup，不上云。
/// 「账号状态」展示的是各接入平台在内核里的真实登录状态。
final class LocalProfileStore: ObservableObject {
    static let shared = LocalProfileStore()

    private static let nicknameKey = "stv.profile.nickname"
    private static let signatureKey = "stv.profile.signature"
    private static let firstLaunchKey = "stv.profile.firstLaunch"

    /// 个性化签名：显示在「我的」平台账号卡片的那行副标题上。
    @Published var signature: String {
        didSet { UserDefaults.standard.set(signature, forKey: Self.signatureKey) }
    }
    /// 首次启动日期：本地记录，「已使用 N 天」按自然日算。
    @Published private(set) var firstLaunch: Date

    @Published var nickname: String {
        didSet { UserDefaults.standard.set(nickname, forKey: Self.nicknameKey) }
    }
    /// 主头像：源图 + 归一化裁剪参数重新导出的 512 透明 PNG，不在预览截图上放大。
    @Published private(set) var avatar: UIImage?
    /// 小尺寸缩略图缓存：账号卡片 / 侧栏 / 列表优先用它，避免大图反复解码。
    @Published private(set) var avatarThumb: UIImage?
    /// 编辑源图（压缩后的原图）：再次打开弹窗时基于它无损继续调整。
    @Published private(set) var avatarSource: UIImage?
    /// 归一化裁剪参数：框边长 / 图片短边、框中心 / 图片宽高，改形状再导出不会发糊。
    @Published private(set) var avatarCrop: AvatarCropParams

    /// 头像形状（@AppStorage("avatarShape") 同一份 key）。旧版本已删除的形状回落到圆形。
    @Published var avatarShape: AvatarShape {
        didSet {
            UserDefaults.standard.set(avatarShape.rawValue, forKey: Self.shapeKey)
            if avatarShape != .circle { AchievementCenter.shared.note("decor.shape") }
            if !avatarFrame.supports(avatarShape) {
                avatarFrame = avatarShape == .circle ? .pink : .none
            }
        }
    }

    /// 个性标签：1～12 字、去重、最多 8 个。
    @Published private(set) var tags: [String]

    static let shapeKey = "avatarShape"

    /// 头像框，持久化在 UserDefaults；全部框跟随任意形状轮廓，已选框不因换形状被清掉。
    @Published var avatarFrame: AvatarFrame {
        didSet {
            UserDefaults.standard.set(avatarFrame.rawValue, forKey: Self.frameKey)
            if avatarFrame != .none { AchievementCenter.shared.note("decor.frame") }
            if !avatarFrame.supports(avatarShape) {
                avatarFrame = avatarShape == .circle ? .pink : .none
                return
            }
        }
    }

    static let frameKey = "stv.profile.avatarFrame"
    private static let cropScaleKey = "stv.profile.avatarCropScale"
    private static let cropXKey = "stv.profile.avatarCropX"
    private static let cropYKey = "stv.profile.avatarCropY"
    /// 旧版「正方形视口 + 缩放/偏移」遗留 key，只在首次迁移时读取，之后清掉。
    private static let legacyScaleKey = "stv.profile.avatarScale"
    private static let legacyOffsetXKey = "stv.profile.avatarOffsetX"
    private static let legacyOffsetYKey = "stv.profile.avatarOffsetY"
    private static let avatarFileKey = "stv.profile.avatarFile"
    private static let avatarThumbFileKey = "stv.profile.avatarThumbFile"
    private static let tagsKey = "stv.profile.tags"
    private static let birthdayKey = "stv.profile.birthday"
    private static let mbtiKey = "stv.profile.mbti"
    private static let showDaysKey = "stv.profile.showDays"
    private static let showStreakKey = "stv.profile.showStreak"
    private static let showBirthdayDateKey = "stv.profile.showBirthdayDate"
    private static let showZodiacKey = "stv.profile.showZodiac"
    private static let showMBTIKey = "stv.profile.showMBTI"
    private static let showBadgeRowKey = "stv.profile.showBadgeRow"
    /// 旧的合并开关，只在首次迁移时读，之后不再使用。
    private static let legacyShowTraitsKey = "stv.profile.showTraits"
    /// 旧的「观看历史分组」开关：1.0.48 起不再存在，只做迁移清理。
    private static let legacyShowHistoryKey = "stv.profile.showHistoryGroup"
    static let maxTags = 8
    /// 显示开关总数（「我的」页可隐藏的六块）。
    static let showFlagCount = 6

    /// 16 型 MBTI：只允许这 16 个值，写入前校验。
    static let mbtiTypes: [String] = [
        "INTJ", "INTP", "ENTJ", "ENTP", "INFJ", "INFP", "ENFJ", "ENFP",
        "ISTJ", "ISFJ", "ESTJ", "ESFJ", "ISTP", "ISFP", "ESTP", "ESFP",
    ]
    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    /// 生日（yyyy-MM-dd）：清空后星座一起消失。
    @Published var birthdayText: String? {
        didSet {
            guard birthdayText != oldValue else { return }
            if let value = birthdayText {
                UserDefaults.standard.set(value, forKey: Self.birthdayKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.birthdayKey)
            }
        }
    }
    /// MBTI：16 型之一，可清空。
    @Published var mbti: String? {
        didSet {
            guard mbti != oldValue else { return }
            if let value = mbti, Self.mbtiTypes.contains(value) {
                UserDefaults.standard.set(value, forKey: Self.mbtiKey)
            } else {
                if mbti != nil { mbti = nil; return }
                UserDefaults.standard.removeObject(forKey: Self.mbtiKey)
            }
        }
    }
    /// 「我的」页显示开关：关掉后对应内容整块隐藏，且不留空白。
    @Published var showDays: Bool {
        didSet { UserDefaults.standard.set(showDays, forKey: Self.showDaysKey) }
    }
    @Published var showStreak: Bool {
        didSet { UserDefaults.standard.set(showStreak, forKey: Self.showStreakKey) }
    }
    /// 显示生日日期（YYYY-MM-DD）。
    @Published var showBirthdayDate: Bool {
        didSet { UserDefaults.standard.set(showBirthdayDate, forKey: Self.showBirthdayDateKey) }
    }
    /// 显示星座（关掉日期只留星座 = 仅显示星座）。
    @Published var showZodiac: Bool {
        didSet { UserDefaults.standard.set(showZodiac, forKey: Self.showZodiacKey) }
    }
    @Published var showMBTI: Bool {
        didSet { UserDefaults.standard.set(showMBTI, forKey: Self.showMBTIKey) }
    }
    @Published var showBadgeRow: Bool {
        didSet { UserDefaults.standard.set(showBadgeRow, forKey: Self.showBadgeRowKey) }
    }
    /// 个性签名长度上限（30～50 字之间取 40）。
    static let signatureLimit = 40
    static let tagLimit = 12

    private static var directoryURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }
    /// 头像目录：文件名带时间戳（Avatar-<毫秒>.png / -thumb.png），每次保存都是新文件，不会命中旧图缓存。
    private static var avatarDirectory: URL? {
        directoryURL?.appendingPathComponent("Avatars", isDirectory: true)
    }
    /// 编辑源图（压缩后原图），沿用旧文件名，老用户的源图可以继续编辑。
    private static var sourceURL: URL? { directoryURL?.appendingPathComponent("STVAvatarSource.jpg") }
    /// 旧版成品图（裁好的透明 PNG / JPG）：只用于首次迁移。
    private static var legacyAvatarURL: URL? { directoryURL?.appendingPathComponent("STVAvatar.png") }
    private static var legacyAvatarJPEGURL: URL? { directoryURL?.appendingPathComponent("STVAvatar.jpg") }

    private init() {
        nickname = UserDefaults.standard.string(forKey: Self.nicknameKey) ?? "我"
        signature = UserDefaults.standard.string(forKey: Self.signatureKey) ?? ""
        let shape = AvatarShape.sanitized(UserDefaults.standard.string(forKey: Self.shapeKey))
        avatarShape = shape
        avatarFrame = AvatarFrame.sanitized(UserDefaults.standard.string(forKey: Self.frameKey), shape: shape)
        let defaults = UserDefaults.standard
        if let scale = defaults.object(forKey: Self.cropScaleKey) as? Double {
            avatarCrop = AvatarCropParams(
                scale: CGFloat(scale),
                centerX: CGFloat(defaults.object(forKey: Self.cropXKey) as? Double ?? 0.5),
                centerY: CGFloat(defaults.object(forKey: Self.cropYKey) as? Double ?? 0.5)
            )
        } else if let oldScale = defaults.object(forKey: Self.legacyScaleKey) as? Double, oldScale > 0.5 {
            // 旧版是「正方形视口里把图放大 1..4 倍」，换算成新裁剪框约为短边的 1/scale；
            // 旧偏移没法精确对应新坐标系，先居中，源图仍在，用户重开弹窗可以继续调。
            avatarCrop = AvatarCropParams(scale: CGFloat(1 / oldScale))
        } else {
            avatarCrop = .default
        }
        tags = (UserDefaults.standard.array(forKey: Self.tagsKey) as? [String]) ?? []
        birthdayText = UserDefaults.standard.string(forKey: Self.birthdayKey)
        let savedMBTI = UserDefaults.standard.string(forKey: Self.mbtiKey)
        mbti = savedMBTI.flatMap { Self.mbtiTypes.contains($0) ? $0 : nil }
        let d = UserDefaults.standard
        showDays = d.object(forKey: Self.showDaysKey) as? Bool ?? true
        showStreak = d.object(forKey: Self.showStreakKey) as? Bool ?? true
        // 旧版只有一个「生日 / 星座 / MBTI」合并开关：升级后按它的值铺到三个独立开关上。
        let legacyTraits = d.object(forKey: Self.legacyShowTraitsKey) as? Bool
        showBirthdayDate = d.object(forKey: Self.showBirthdayDateKey) as? Bool ?? (legacyTraits ?? true)
        showZodiac = d.object(forKey: Self.showZodiacKey) as? Bool ?? (legacyTraits ?? true)
        showMBTI = d.object(forKey: Self.showMBTIKey) as? Bool ?? (legacyTraits ?? true)
        showBadgeRow = d.object(forKey: Self.showBadgeRowKey) as? Bool ?? true
        // 「观看历史分组」开关已移除，清掉残留 key，避免旧备份/旧配置继续影响判断。
        if d.object(forKey: Self.legacyShowHistoryKey) != nil {
            d.removeObject(forKey: Self.legacyShowHistoryKey)
        }
        if d.object(forKey: Self.legacyShowTraitsKey) != nil {
            d.removeObject(forKey: Self.legacyShowTraitsKey)
        }
        if let saved = UserDefaults.standard.object(forKey: Self.firstLaunchKey) as? Date {
            firstLaunch = saved
        } else {
            firstLaunch = Date()
            UserDefaults.standard.set(firstLaunch, forKey: Self.firstLaunchKey)
        }
        let avatarDir = Self.avatarDirectory
        if let name = defaults.string(forKey: Self.avatarFileKey),
           let dir = avatarDir,
           let data = try? Data(contentsOf: dir.appendingPathComponent(name)) {
            avatar = UIImage(data: data)
        } else if let url = Self.legacyAvatarURL, let data = try? Data(contentsOf: url) {
            avatar = UIImage(data: data)
        } else if let url = Self.legacyAvatarJPEGURL, let data = try? Data(contentsOf: url) {
            avatar = UIImage(data: data)
        }
        if let name = defaults.string(forKey: Self.avatarThumbFileKey),
           let dir = avatarDir,
           let data = try? Data(contentsOf: dir.appendingPathComponent(name)) {
            avatarThumb = UIImage(data: data)
        }
        if let url = Self.sourceURL, let data = try? Data(contentsOf: url),
           let image = AvatarImagePipeline.preparedSource(from: data) {
            avatarSource = image
        }
    }

    /// 生日转 Date（DatePicker 用）。
    var birthdayDate: Date? {
        birthdayText.flatMap { Self.dayFormatter.date(from: $0) }
    }

    /// 由生日即时算出的星座；没设生日时为空。
    var zodiac: String? {
        birthdayDate.map { Self.zodiacName(for: $0) }
    }

    /// 当前打开了几个显示开关。
    var showFlagsEnabledCount: Int {
        [showDays, showStreak, showBirthdayDate, showZodiac, showMBTI, showBadgeRow].filter { $0 }.count
    }

    /// 星座：按每月起始日扫描，12/22 之后落回摩羯。
    static func zodiacName(for date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let month = cal.component(.month, from: date)
        let day = cal.component(.day, from: date)
        let starts: [(month: Int, day: Int, name: String)] = [
            (1, 20, "水瓶座"), (2, 19, "双鱼座"), (3, 21, "白羊座"), (4, 20, "金牛座"),
            (5, 21, "双子座"), (6, 22, "巨蟹座"), (7, 23, "狮子座"), (8, 23, "处女座"),
            (9, 23, "天秤座"), (10, 24, "天蝎座"), (11, 23, "射手座"), (12, 22, "摩羯座"),
        ]
        // 从后往前找：第一个「今天已过起始日」的星座就是当前星座。
        for item in starts.reversed() {
            if month > item.month || (month == item.month && day >= item.day) {
                return item.name
            }
        }
        return "摩羯座"
    }

    /// 使用天数，从首次启动当天算起，最少 1 天。
    var daysUsed: Int {
        let cal = Calendar.current
        let from = cal.startOfDay(for: firstLaunch)
        let to = cal.startOfDay(for: Date())
        let days = cal.dateComponents([.day], from: from, to: to).day ?? 0
        return max(1, days + 1)
    }

    func setSignature(_ value: String) {
        signature = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.signatureLimit))
        if !signature.isEmpty { AchievementCenter.shared.note("identity.signature") }
    }

    // MARK: 个性标签

    @discardableResult
    func addTag(_ raw: String) -> Bool {
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty, v.count <= Self.tagLimit, !tags.contains(v), tags.count < Self.maxTags else { return false }
        tags.append(v)
        persistTags()
        AchievementCenter.shared.note("identity.tags")
        return true
    }

    func removeTag(_ tag: String) {
        tags.removeAll { $0 == tag }
        persistTags()
    }

    @discardableResult
    func updateTag(_ old: String, to raw: String) -> Bool {
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty, v.count <= Self.tagLimit,
              let index = tags.firstIndex(of: old),
              v == old || !tags.contains(v) else { return false }
        tags[index] = v
        persistTags()
        return true
    }

    private func persistTags() {
        UserDefaults.standard.set(tags, forKey: Self.tagsKey)
    }

    // MARK: 头像

    /// 保存一次完整的头像编辑结果：源图 + 归一化裁剪参数 + 形状 + 头像框。
    /// 展示用 512 透明 PNG 与 160 缩略图都用「源图重新渲染」，不是预览截图放大，二次改形状不会发糊。
    func commitAvatar(source: UIImage, crop: AvatarCropParams, shape: AvatarShape, frame: AvatarFrame) {
        let prepared = AvatarImagePipeline.preparedSource(source)
        let clampedCrop = crop.clamped(for: prepared.size)

        avatarShape = shape
        avatarFrame = frame

        avatarCrop = clampedCrop
        persistCrop(clampedCrop)

        avatarSource = prepared
        persistSource(prepared)

        let full = AvatarImagePipeline.render(prepared, params: clampedCrop, shape: avatarShape,
                                              pixel: AvatarImagePipeline.exportPixel)
        let thumb = AvatarImagePipeline.render(prepared, params: clampedCrop, shape: avatarShape,
                                               pixel: AvatarImagePipeline.thumbPixel)
        publish(full: full, thumb: thumb)
        AchievementCenter.shared.note("identity.avatar")
    }

    /// 「恢复默认头像」：清掉源图、裁剪参数与成品图；形状 / 头像框保持不变。
    func removeAvatar() {
        avatar = nil
        avatarThumb = nil
        avatarSource = nil
        avatarCrop = .default
        persistCrop(.default)

        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.avatarFileKey)
        defaults.removeObject(forKey: Self.avatarThumbFileKey)
        // 旧版正方形视口留下的缩放/偏移 key 一并清掉，不再参与任何计算。
        defaults.removeObject(forKey: Self.legacyScaleKey)
        defaults.removeObject(forKey: Self.legacyOffsetXKey)
        defaults.removeObject(forKey: Self.legacyOffsetYKey)

        if let dir = Self.avatarDirectory { try? FileManager.default.removeItem(at: dir) }
        for url in [Self.legacyAvatarURL, Self.legacyAvatarJPEGURL, Self.sourceURL].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 备份还原：用备份里的源图 + 参数重新渲染，和本机编辑走同一条管线。
    func restoreAvatar(sourceData: Data, crop: AvatarCropParams, shape: AvatarShape, frame: AvatarFrame) {
        guard let image = AvatarImagePipeline.preparedSource(from: sourceData) else { return }
        commitAvatar(source: image, crop: crop, shape: shape, frame: frame)
    }

    /// 备份用源图：优先读已经压缩好的源图文件，避免每次备份重新编码大图。
    var avatarSourceBackupData: Data? {
        if let url = Self.sourceURL, let data = try? Data(contentsOf: url), !data.isEmpty {
            return data
        }
        return avatarSource?.jpegData(compressionQuality: 0.85)
    }

    // MARK: 头像文件

    private func persistCrop(_ crop: AvatarCropParams) {
        let defaults = UserDefaults.standard
        defaults.set(Double(crop.scale), forKey: Self.cropScaleKey)
        defaults.set(Double(crop.centerX), forKey: Self.cropXKey)
        defaults.set(Double(crop.centerY), forKey: Self.cropYKey)
    }

    private func persistSource(_ image: UIImage) {
        guard let url = Self.sourceURL, let data = image.jpegData(compressionQuality: 0.92) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// 写新文件（时间戳命名）+ 更新内存，再清上一版图片：不会命中旧图缓存。
    private func publish(full: UIImage?, thumb: UIImage?) {
        guard let directory = Self.avatarDirectory, let full, let fullData = full.pngData() else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let fullName = "Avatar-\(stamp).png"
        let fullURL = directory.appendingPathComponent(fullName)
        do {
            try fullData.write(to: fullURL, options: .atomic)
        } catch {
            // 写不了新文件就保留上一版，不要把旧图清掉。
            return
        }

        var keep: Set<String> = [fullName]
        let defaults = UserDefaults.standard
        defaults.set(fullName, forKey: Self.avatarFileKey)
        avatar = UIImage(data: fullData) ?? full

        if let thumb, let thumbData = thumb.pngData() {
            let thumbName = "Avatar-\(stamp)-thumb.png"
            let thumbURL = directory.appendingPathComponent(thumbName)
            do {
                try thumbData.write(to: thumbURL, options: .atomic)
                keep.insert(thumbName)
                defaults.set(thumbName, forKey: Self.avatarThumbFileKey)
                avatarThumb = UIImage(data: thumbData) ?? thumb
            } catch {
                // 缩略图写失败：直接复用主图，并清掉可能指向旧文件的 key（旧文件随后会被 prune 删掉）。
                defaults.removeObject(forKey: Self.avatarThumbFileKey)
                avatarThumb = full
            }
        } else {
            defaults.removeObject(forKey: Self.avatarThumbFileKey)
            avatarThumb = full
        }

        pruneAvatarFiles(keeping: keep)
        for url in [Self.legacyAvatarURL, Self.legacyAvatarJPEGURL].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func pruneAvatarFiles(keeping names: Set<String>) {
        guard let directory = Self.avatarDirectory,
              let items = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                       includingPropertiesForKeys: nil) else { return }
        for url in items where !names.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func rename(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        nickname = trimmed.isEmpty ? "我" : trimmed
    }
}

/// 「我的」顶部账号卡（审计第一批重设计）：头像 + 昵称 + 签名 + 标签行，
/// 下接数据统计行与佩戴徽章区；卡片高度完全由内容决定，不留大片空白。
/// 签名 / 生日 / 星座 / MBTI / 徽章行只读，编辑入口仍是右上角箭头进展示设置。
struct ProfileAccountSection: View {
    /// true = 嵌在别的容器里（如「个人资料与展示设置」弹窗的实时预览）：不再自带外部水平边距。
    var embedded = false
    @ObservedObject private var store = LocalProfileStore.shared
    @ObservedObject private var center = AchievementCenter.shared
    @ObservedObject private var library = LibraryStore.shared
    /// 读 environment 才能随卡片透明度滑杆失效重绘（静态 token 不会让本视图 body 重算）。
    @Environment(\.stvCardOpacity) private var cardOpacity
    @State private var editingName = false
    @State private var draftName = ""
    @State private var showAvatar = false
    @State private var showShowcase = false
    @State private var toast: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            identity
            Divider().overlay(STVTheme.divider)
            statsRow
            // 主页唯一的徽章展示：说明行 + 单行横滑；没佩戴或关掉开关时整区隐藏，不留空行。
            if store.showBadgeRow, !center.wornBadges.isEmpty {
                Divider().overlay(STVTheme.divider)
                PinnedBadgesRow()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accountGround, in: RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous)
                .strokeBorder(STVTheme.cardBorder, lineWidth: 0.8)
        }
        .overlay(alignment: .topTrailing) {
            // 唯一进入「个人资料与展示设置」的入口：右上角原生小箭头（热区 44pt）。
            Button {
                DS.tick()
                showShowcase = true
            } label: {
                Image(systemName: "chevron.right")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.textTertiary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 2)
            .padding(.top, 2)
            .accessibilityLabel("个人资料与展示设置")
            .accessibilityIdentifier("profile.accountCard.edit")
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous))
        // 和设置卡片同一套外部边距：宽度与首页 / 发现 / 找剧一致，左缘贴住「我的」标题。
        .padding(.horizontal, embedded ? 0 : 16)
        .accessibilityIdentifier("profile.accountCard")
        .alert("修改昵称", isPresented: $editingName) {
            TextField("昵称", text: $draftName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                store.rename(draftName)
                AchievementCenter.shared.note("identity.rename")
                toast = "昵称已更新"
            }
        } message: {
            Text("昵称只存在这台设备，并随 .idjbackup 一起备份。")
        }
        .sheet(isPresented: $showAvatar) {
            // 小窗口 / 底部卡片，不铺满全屏、不透明穿透背景。
            AvatarEditorSheet()
        }
        .sheet(isPresented: $showShowcase) {
            ProfileShowcaseSheet()
        }
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: DS.Metric.toastSheetBottom)
    }

    // MARK: 资料区（头像左、信息右、顶部对齐）

    private var identity: some View {
        HStack(alignment: .top, spacing: 14) {
            avatar
            // 昵称 / 签名 / 标签行：统一 6pt 行距，整体与头像顶部对齐。
            VStack(alignment: .leading, spacing: 6) {
                nameRow
                signatureLine
                tagRow
            }
            .padding(.top, 1)
            // 右上角箭头占位，昵称再长也不会被箭头压住。
            .padding(.trailing, 18)
            // 占满头像右侧剩余宽，标签行才有确定的折行宽度。
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 与全站卡片同一档透明度（STVTheme.card / 卡片透明度滑杆），不再单独写死 0.90/0.92。
    private var accountGround: Color { STVTheme.card(opacity: cardOpacity) }

    /// 第一行：昵称放大加粗 + 铅笔。天数 / 连续打卡已移入标签行与统计行，不再挤昵称旁。
    private var nameRow: some View {
        HStack(spacing: 7) {
            nicknameText
            nameEditButton
        }
    }

    private var nicknameText: some View {
        Text(store.nickname)
            .dsFont(23, .heavy, relativeTo: .title2)
            .foregroundStyle(STVTheme.textPrimary)
            .lineLimit(1)
            .truncationMode(.tail)
            .minimumScaleFactor(0.85)
            .layoutPriority(1)
    }

    private var nameEditButton: some View {
        Button {
            DS.tick()
            draftName = store.nickname
            editingName = true
        } label: {
            Image(systemName: "pencil")
                .font(.stv(10, weight: .bold))
                .foregroundStyle(STVTheme.textSecondary)
                .frame(width: 22, height: 22)
                .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("修改昵称")
    }

    /// 第二行：个性签名只读展示（禁止编辑），最多两行；为空时整行不渲染。
    @ViewBuilder private var signatureLine: some View {
        if !store.signature.isEmpty {
            Text(store.signature)
                .dsFont(13, role: .body)
                .foregroundStyle(STVTheme.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("profile.signature")
        }
    }

    // MARK: 标签行（已使用天数 / 生日星座 / MBTI / 个性标签，只读）

    /// 生日部分要展示的内容：日期（受开关控制）+ 星座（受开关控制）。
    private var birthChipVisible: Bool {
        (store.showBirthdayDate && store.birthdayText != nil) || (store.showZodiac && store.zodiac != nil)
    }

    private var tagRowVisible: Bool {
        store.showDays || birthChipVisible || (store.showMBTI && store.mbti != nil) || !store.tags.isEmpty
    }

    /// 标签行：胶囊同规格、自动折行；每一项仍受各自显示开关控制，全关且无个性标签时整行不渲染。
    @ViewBuilder private var tagRow: some View {
        if tagRowVisible {
            ProfileTagFlow(spacing: 6) {
                if store.showDays {
                    tagChip {
                        HStack(spacing: 3) {
                            Image(systemName: "calendar").font(.stv(9, weight: .semibold))
                            Text("已使用").font(.stv(11))
                            Text("\(store.daysUsed)").font(.stv(11, weight: .semibold)).monospacedDigit()
                            Text("天").font(.stv(11))
                        }
                    }
                    .accessibilityIdentifier("profile.days")
                }
                if birthChipVisible {
                    tagChip {
                        HStack(spacing: 4) {
                            Text("🎂").font(.stv(10))
                            if store.showBirthdayDate, let day = store.birthdayText {
                                Text(day).font(.stv(11, weight: .medium)).monospacedDigit()
                            }
                            if store.showZodiac, let zodiac = store.zodiac {
                                Text(zodiac).font(.stv(11))
                            }
                        }
                    }
                    .accessibilityIdentifier("profile.birthday")
                }
                if store.showMBTI, let mbti = store.mbti {
                    tagChip {
                        Text(mbti).font(.stv(11, weight: .medium)).monospacedDigit()
                    }
                    .accessibilityIdentifier("profile.mbti")
                }
                ForEach(store.tags, id: \.self) { tag in
                    tagChip {
                        Text(tag).font(.stv(11))
                    }
                }
            }
            .padding(.top, 2)
            .accessibilityIdentifier("profile.tagRow")
        }
    }

    private func tagChip<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .foregroundStyle(STVTheme.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, DS.Space.sm)
            .padding(.vertical, 4)
            .background(STVTheme.glassBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(STVTheme.borderSubtle, lineWidth: 0.6))
    }

    // MARK: 数据统计行（全部取现有 store 的真实数据）

    /// 看过集数：本机没有逐集观看计数器，按观看历史里每部剧「看到第 N 集」的集号求和
    /// （跳集会高估、删历史会减少，是现有数据下最接近的口径）。
    private var episodesWatched: Int {
        library.continueWatching.reduce(0) { $0 + max($1.episodeNumber, 0) }
    }

    private var statsRow: some View {
        HStack(alignment: .top, spacing: 8) {
            statItem(value: library.favorites.count, label: "收藏数")
            statItem(value: episodesWatched, label: "看过集数")
            statItem(value: center.unlockedCount, label: "成就数")
            if store.showStreak {
                statItem(value: center.streakDays, label: "连续打卡")
            }
        }
        .accessibilityIdentifier("profile.stats")
    }

    private func statItem(value: Int, label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.stv(18, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(STVTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.stv(11))
                .foregroundStyle(STVTheme.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(value)")
    }

    // MARK: Avatar

    private var avatar: some View {
        Button {
            DS.tick()
            showAvatar = true
        } label: {
            // 头像右下角不再叠小相机；点头像本身进编辑页换图。
            AvatarView(size: 72)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("编辑头像")
        .accessibilityIdentifier("profile.avatar")
    }
}

/// 标签行折行布局：胶囊按自然宽从左到右排，放不下换行；高度由行数决定。
private struct ProfileTagFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                widest = max(widest, x - spacing)
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        widest = max(widest, x > 0 ? x - spacing : 0)
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 个性标签编辑：新增 / 改名 / 删除，1～12 字、自动去重。
struct TagsEditorSheet: View {
    @ObservedObject private var store = LocalProfileStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var editing: String?
    @State private var toast: String?

    private var canAdd: Bool {
        let v = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !v.isEmpty && v.count <= LocalProfileStore.tagLimit
            && !store.tags.contains(v) && store.tags.count < LocalProfileStore.maxTags
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        TextField(editing == nil ? "新标签（1～12 字）" : "修改标签", text: $draft)
                            .font(.stv(15))
                            .foregroundStyle(STVTheme.textPrimary)
                            .padding(.horizontal, DS.Space.md)
                            .frame(height: 42)
                            .background(STVTheme.glassBackground, in: Capsule())
                            .onSubmit { commit() }
                        Button {
                            commit()
                        } label: {
                            Text(editing == nil ? "添加" : "保存")
                                .font(.stv(14, weight: .semibold))
                                .foregroundStyle(canAdd ? STVTheme.accentOnPrimary : STVTheme.textTertiary)
                                .padding(.horizontal, 14)
                                .frame(height: 42)
                                .background(canAdd ? STVTheme.accentPrimary : STVTheme.glassBackground, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canAdd)
                    }

                    if store.tags.isEmpty {
                        Text("暂无标签。标签会显示在昵称下方，最多 \(LocalProfileStore.maxTags) 个。")
                            .font(.stv(12))
                            .foregroundStyle(STVTheme.textTertiary)
                            .padding(.horizontal, DS.Space.xs)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(store.tags, id: \.self) { tag in
                                HStack(spacing: 10) {
                                    Text(tag)
                                        .font(.stv(15))
                                        .foregroundStyle(STVTheme.textPrimary)
                                    Spacer(minLength: 0)
                                    Button {
                                        editing = tag
                                        draft = tag
                                    } label: {
                                        Text("改名")
                                            .font(.stv(12, weight: .medium))
                                            .foregroundStyle(STVTheme.accentPrimary)
                                    }
                                    .buttonStyle(.plain)
                                    Button(role: .destructive) {
                                        store.removeTag(tag)
                                        if editing == tag { editing = nil; draft = "" }
                                        toast = "已删除"
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.stv(12, weight: .medium))
                                            .foregroundStyle(STVTheme.danger)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.vertical, 11)
                                .padding(.horizontal, 14)
                                if tag != store.tags.last {
                                    Divider().overlay(STVTheme.divider).padding(.leading, 14)
                                }
                            }
                        }
                        .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous).stroke(STVTheme.borderSubtle, lineWidth: 0.7))
                    }
                }
                .padding(16)
            }
            .background(STVTheme.sheet.ignoresSafeArea())
            .navigationTitle("个性标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { dismiss() } }
            }
        }
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: DS.Metric.toastSheetBottom)
    }

    private func commit() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editing {
            if store.updateTag(editing, to: value) {
                self.editing = nil
                draft = ""
                toast = "已保存"
            } else {
                toast = "标签重复或超长"
            }
        } else {
            if store.addTag(value) {
                draft = ""
                toast = "已添加"
            } else {
                toast = "标签重复或超长"
            }
        }
    }
}

/// 「我的」页的平台账号卡：位置在「片源插件账号」上方。
/// 副标题那行就是个性签名（没写签名时显示「已登录 x/8 个平台 · 已使用 x 天」）。
struct PlatformAccountsCard: View {
    /// true = 只画「账号管理」卡里的一行（自带弹窗），不再单独占一张卡。
    var rowStyle = false
    @ObservedObject private var store = LocalProfileStore.shared
    @StateObject private var status = DiscoverStatusStore()
    @State private var signed: [String: Bool] = [:]
    @State private var loginPlatform: DiscoverPlatform?
    @State private var showManage = false
    @State private var toast: String?

    /// 只数能网页登录的平台；免登录 / 需装插件的不进分母。
    private var total: Int { DiscoverPlatform.all.filter(\.supportsCookieLogin).count }
    private var signedCount: Int {
        DiscoverPlatform.all.filter { $0.supportsCookieLogin && signed[$0.mode] == true }.count
    }

    private var subtitle: String {
        guard MyDouyinCoreBuiltin.isLinked else { return "内核未内置，平台账号暂不可用" }
        return signedCount == 0 ? "还没有登录任何平台" : "已登录 \(signedCount)/\(total) 个平台"
    }

    var body: some View {
        if rowStyle {
            Button {
                DS.tick()
                showManage = true
            } label: {
                DSRowLabel(title: "平台账号", icon: "person.2.badge.key", subtitle: subtitle, chevron: true).dsRow()
            }
            .buttonStyle(DSRowPress())
            .task { await refreshAuth() }
            .sheet(isPresented: $showManage) { manageSheet }
            .accessibilityIdentifier("profile.platformAccounts")
        } else {
            cardBody
        }
    }

    private var cardBody: some View {
        Button {
            DS.tick()
            showManage = true
        } label: {
            HStack(spacing: 12) {
                IconWell(systemName: "person.2.badge.key", size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text("平台账号")
                        .dsFont(16, .semibold, relativeTo: .headline)
                        .foregroundStyle(STVTheme.text)
                    Text(subtitle)
                        .dsFont(12, relativeTo: .caption)
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.tertiary)
            }
            .padding(14)
            .dsCard(DS.Radius.xl)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, DS.Space.page)
        .task { await refreshAuth() }
        .sheet(isPresented: $showManage) { manageSheet }
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: DS.Metric.toastSheetBottom)
        .accessibilityIdentifier("profile.platformAccounts")
    }

    // MARK: Sheet

    private var manageSheet: some View {
        AppModalContainer(
            title: "平台账号",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { showManage = false }
        ) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("平台登录")
                                .dsFont(13, .semibold, relativeTo: .footnote)
                                .foregroundStyle(STVTheme.secondary)
                            Spacer()
                            Text("已登录 \(signedCount)/\(total)")
                                .dsFont(12, relativeTo: .caption2)
                                .foregroundStyle(STVTheme.tertiary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                            ForEach(DiscoverPlatform.all) { platform in
                                platformTile(platform)
                            }
                        }
                    }
                    Text("各平台登录态由内核保存在本机，不经过任何服务端。头像、昵称与个性签名请在「我的」账号卡片里编辑。")
                        .dsFont(11, relativeTo: .caption2)
                        .foregroundStyle(STVTheme.tertiary)
                }
                .padding(16)
        }
        .sheet(item: $loginPlatform) { platform in
            CoreLoginSheet(platform: platform)
                .onDisappear { Task { await refreshAuth() } }
        }
    }

    private func platformTile(_ platform: DiscoverPlatform) -> some View {
        let isSigned = signed[platform.mode] ?? false
        let linked = status.state(platform.mode) != .notLinked
        return Button {
            guard platform.supportsCookieLogin, !isSigned else { return }
            DS.tick()
            loginPlatform = platform
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isSigned ? STVTheme.ok : platform.tint.opacity(0.85))
                        .frame(width: 8, height: 8)
                    Text(platform.name)
                        .dsFont(14, .medium, relativeTo: .subheadline)
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                Text(isSigned ? "已登录"
                         : status.state(platform.mode) == .notInstalled ? "需安装插件"
                         : (platform.supportsCookieLogin ? (linked ? "点此登录" : "未内置") : "免登录"))
                    .dsFont(11, relativeTo: .caption2)
                    .foregroundStyle(isSigned ? STVTheme.ok : STVTheme.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous).stroke(STVTheme.glassBorder, lineWidth: 0.7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("profile.platform.\(platform.id)")
    }



    @MainActor
    private func refreshAuth() async {
        guard MyDouyinCoreBuiltin.isLinked else { return }
        var map: [String: Bool] = [:]
        for platform in DiscoverPlatform.all {
            if let state = try? await CoreModeClient.shared.authState(platform.mode),
               let value = state.signedIn {
                map[platform.mode] = value
            }
        }
        signed = map
        await status.refresh()
    }
}

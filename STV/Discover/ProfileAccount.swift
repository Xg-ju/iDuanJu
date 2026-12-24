import SwiftUI
import PhotosUI
import UIKit

/// 会员状态图标（资料卡昵称旁的自定标识，可在编辑页换）。
enum MemberBadgeIcon: String, CaseIterable, Identifiable {
    case crown, star, diamond, sparkles, heart, bolt, moon, flame
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .crown: return "crown.fill"
        case .star: return "star.fill"
        case .diamond: return "diamond.fill"
        case .sparkles: return "sparkles"
        case .heart: return "heart.fill"
        case .bolt: return "bolt.fill"
        case .moon: return "moon.fill"
        case .flame: return "flame.fill"
        }
    }
    var title: String {
        switch self {
        case .crown: return "皇冠"
        case .star: return "星星"
        case .diamond: return "钻石"
        case .sparkles: return "闪光"
        case .heart: return "爱心"
        case .bolt: return "闪电"
        case .moon: return "月亮"
        case .flame: return "火焰"
        }
    }
}

/// 会员状态配色：渐变底 + 对应前景字色，深浅色下都成立（不跟随主题高亮，用户自选）。
enum MemberBadgeColor: String, CaseIterable, Identifiable {
    case gold, pink, purple, blue, mint, red, silver, ink
    var id: String { rawValue }
    var title: String {
        switch self {
        case .gold: return "鎏金"
        case .pink: return "樱粉"
        case .purple: return "丁香紫"
        case .blue: return "晴空蓝"
        case .mint: return "薄荷绿"
        case .red: return "宝石红"
        case .silver: return "铂银"
        case .ink: return "曜石"
        }
    }
    var gradient: [Color] {
        switch self {
        case .gold: return [Color(red: 1.00, green: 0.84, blue: 0.43), Color(red: 0.91, green: 0.64, blue: 0.13)]
        case .pink: return [Color(red: 1.00, green: 0.65, blue: 0.75), Color(red: 0.91, green: 0.40, blue: 0.55)]
        case .purple: return [Color(red: 0.74, green: 0.59, blue: 1.00), Color(red: 0.58, green: 0.36, blue: 0.93)]
        case .blue: return [Color(red: 0.43, green: 0.69, blue: 1.00), Color(red: 0.15, green: 0.47, blue: 0.95)]
        case .mint: return [Color(red: 0.33, green: 0.85, blue: 0.70), Color(red: 0.08, green: 0.64, blue: 0.52)]
        case .red: return [Color(red: 0.94, green: 0.38, blue: 0.42), Color(red: 0.81, green: 0.11, blue: 0.15)]
        case .silver: return [Color(red: 0.92, green: 0.94, blue: 0.97), Color(red: 0.71, green: 0.76, blue: 0.85)]
        case .ink: return [Color(red: 0.24, green: 0.24, blue: 0.28), Color(red: 0.08, green: 0.08, blue: 0.10)]
        }
    }
    /// 渐变底上的字色：浅底（金/银/粉）用深字，其余白字。
    var onColor: Color {
        switch self {
        case .gold, .silver: return Color(red: 0.30, green: 0.20, blue: 0.02)
        case .pink, .mint: return Color(red: 0.16, green: 0.10, blue: 0.12)
        case .purple, .blue, .red, .ink: return .white
        }
    }
}

/// 会员状态 pill：渐变底 + 手绘虚线描边 + 右上小星星，与手绘金主题同语言。
/// 纯展示组件，资料卡与编辑页预览共用同一份。
struct MemberStatusPill: View {
    let text: String
    let icon: MemberBadgeIcon
    let color: MemberBadgeColor
    var fontSize: CGFloat = 11

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon.symbol)
                .font(.stv(fontSize, weight: .bold))
            Text(text.isEmpty ? "会员" : text)
                .font(.stv(fontSize, weight: .heavy))
                .lineLimit(1)
        }
        .foregroundStyle(color.onColor)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            LinearGradient(colors: color.gradient, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(color.onColor.opacity(0.45),
                              style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [4, 3]))
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            YMDoodleSparkle()
                .fill(color.gradient[0])
                .frame(width: 9, height: 9)
                .rotationEffect(.degrees(12))
                .offset(x: 3, y: -4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .fixedSize()
        .accessibilityLabel("会员状态 \(text.isEmpty ? "会员" : text)")
    }
}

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
                avatarFrame = avatarShape == .circle ? .gradient : .none
            }
        }
    }

    /// 个性标签：1～12 字、去重、最多 8 个。
    @Published private(set) var tags: [String]

    static let shapeKey = "avatarShape"

    /// 用户上传的自定义头像框（透明 PNG，存独立目录，删头像不误删框）。
    @Published private(set) var customFrameImage: UIImage?

    /// 头像框（无边框 / 彩虹 / 自定义，入口在自定义外观页），持久化在 UserDefaults；跟随任意形状轮廓。
    @Published var avatarFrame: AvatarFrame {
        didSet {
            UserDefaults.standard.set(avatarFrame.rawValue, forKey: Self.frameKey)
            if avatarFrame != .none { AchievementCenter.shared.note("decor.frame") }
            if !avatarFrame.supports(avatarShape) {
                avatarFrame = avatarShape == .circle ? .gradient : .none
                return
            }
        }
    }

    static let frameKey = "stv.profile.avatarFrame"
    private static let customFrameFileKey = "stv.profile.customFrameFile"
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
    private static let memberEnabledKey = "stv.profile.memberEnabled"
    private static let memberTextKey = "stv.profile.memberText"
    private static let memberIconKey = "stv.profile.memberIcon"
    private static let memberColorKey = "stv.profile.memberColor"
    /// 会员状态文案上限（昵称旁一小块，长了会挤昵称）。
    static let memberTextLimit = 10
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
    /// 会员状态（资料卡昵称旁的自定标识，文案/图标/颜色都可在编辑页改；不代表任何平台权益）。
    @Published var memberEnabled: Bool {
        didSet { UserDefaults.standard.set(memberEnabled, forKey: Self.memberEnabledKey) }
    }
    @Published var memberText: String {
        didSet { UserDefaults.standard.set(memberText, forKey: Self.memberTextKey) }
    }
    @Published var memberIcon: MemberBadgeIcon {
        didSet { UserDefaults.standard.set(memberIcon.rawValue, forKey: Self.memberIconKey) }
    }
    @Published var memberColor: MemberBadgeColor {
        didSet { UserDefaults.standard.set(memberColor.rawValue, forKey: Self.memberColorKey) }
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
    /// 自定义头像框目录：与头像成品图分开，「恢复默认头像」清 Avatars 时不连带删框。
    private static var customFrameDirectory: URL? {
        directoryURL?.appendingPathComponent("CustomAvatarFrame", isDirectory: true)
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
        // 先载自定义框图：选了自定义但图已丢（清数据/换机无备份）时回落彩虹/无边框，不留空框。
        var loadedCustomFrame: UIImage?
        if let name = UserDefaults.standard.string(forKey: Self.customFrameFileKey),
           let dir = Self.customFrameDirectory,
           let data = try? Data(contentsOf: dir.appendingPathComponent(name)) {
            loadedCustomFrame = UIImage(data: data)
        }
        customFrameImage = loadedCustomFrame
        let savedFrame = AvatarFrame.sanitized(UserDefaults.standard.string(forKey: Self.frameKey), shape: shape)
        avatarFrame = (savedFrame == .custom && loadedCustomFrame == nil)
            ? (shape == .circle ? .gradient : .none)
            : savedFrame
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
        memberEnabled = d.object(forKey: Self.memberEnabledKey) as? Bool ?? true
        memberText = d.string(forKey: Self.memberTextKey) ?? "SVIP"
        memberIcon = d.string(forKey: Self.memberIconKey).flatMap(MemberBadgeIcon.init(rawValue:)) ?? .crown
        memberColor = d.string(forKey: Self.memberColorKey).flatMap(MemberBadgeColor.init(rawValue:)) ?? .gold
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
        [showStreak, showBirthdayDate, showZodiac, showMBTI, showBadgeRow].filter { $0 }.count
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

    /// 自定义外观页改头像形状：落盘后用源图 + 裁剪参数按新形状重新渲染，
    /// 否则成品 PNG 还是旧形状的透明角（圆→圆角方形会缺角）。无源图（老数据）只改形状，
    /// 展示层 AvatarView 会按新形状裁剪。
    func setAvatarShape(_ shape: AvatarShape) {
        guard shape != avatarShape else { return }
        avatarShape = shape
        guard let source = avatarSource else { return }
        let full = AvatarImagePipeline.render(source, params: avatarCrop, shape: shape,
                                              pixel: AvatarImagePipeline.exportPixel)
        let thumb = AvatarImagePipeline.render(source, params: avatarCrop, shape: shape,
                                               pixel: AvatarImagePipeline.thumbPixel)
        publish(full: full, thumb: thumb)
    }

    /// 上传自定义头像框：校验 PNG 透明图后落盘（时间戳命名防缓存）并自动选中。
    /// 返回错误文案，nil = 成功。
    @discardableResult
    func setCustomFrame(data: Data) -> String? {
        let result = AvatarImagePipeline.customFrameImage(from: data)
        guard let image = result.image, let png = image.pngData() else {
            return result.error ?? "头像框导入失败，换一张试试。"
        }
        guard let dir = Self.customFrameDirectory else { return "存不下头像框，稍后再试。" }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "Frame-\(Int(Date().timeIntervalSince1970 * 1000)).png"
        do {
            try png.write(to: dir.appendingPathComponent(name), options: .atomic)
        } catch {
            return "存不下头像框，稍后再试。"
        }
        // 只保留最新一张，旧框文件清掉。
        if let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            for file in files where file != name {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(file))
            }
        }
        UserDefaults.standard.set(name, forKey: Self.customFrameFileKey)
        customFrameImage = UIImage(data: png) ?? image
        avatarFrame = .custom
        return nil
    }

    /// 删除自定义头像框：清文件与选择，当前正用自定义时回落无边框。
    func removeCustomFrame() {
        customFrameImage = nil
        UserDefaults.standard.removeObject(forKey: Self.customFrameFileKey)
        if let dir = Self.customFrameDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
        if avatarFrame == .custom { avatarFrame = .none }
    }

    /// 备份用自定义框 PNG：优先读已落盘文件。
    var customFrameBackupData: Data? {
        if let name = UserDefaults.standard.string(forKey: Self.customFrameFileKey),
           let dir = Self.customFrameDirectory,
           let data = try? Data(contentsOf: dir.appendingPathComponent(name)), !data.isEmpty {
            return data
        }
        return customFrameImage?.pngData()
    }

    /// 备份还原自定义框：只恢复图本身，是否选中由备份里的 avatarFrame 决定
    /// （调用方须先调本方法、再设 avatarFrame，避免未选中也被自动切过去）。
    func restoreCustomFrame(data: Data) {
        let keepSelection = avatarFrame
        _ = setCustomFrame(data: data)
        if keepSelection != .custom { avatarFrame = keepSelection }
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

/// 「我的」顶部账号卡：头像 + 昵称 + 签名 + 标签行，徽章在头像下方左对齐
/// （成就入口在徽章行右侧）；统计数字与下方继续/历史/收藏重复，不再单设统计行。
/// 卡片高度完全由内容决定，不留大片空白。
/// 签名 / 生日 / 星座 / MBTI / 徽章行只读，编辑入口仍是右上角箭头进展示设置。
struct ProfileAccountSection: View {
    /// true = 嵌在别的容器里（如「个人资料与展示设置」弹窗的实时预览）：不再自带外部水平边距。
    var embedded = false
    @ObservedObject private var store = LocalProfileStore.shared
    @ObservedObject private var center = AchievementCenter.shared
    /// 读 environment 才能随卡片透明度滑杆失效重绘（静态 token 不会让本视图 body 重算）。
    @Environment(\.stvCardOpacity) private var cardOpacity
    /// 卡片的三个弹窗只走一个 `sheet(item:)`：同一视图叠多个 `sheet(isPresented:)`
    /// 时只有最后一个（展示设置箭头）能弹，成就入口 / 头像点了没反应（真机已复现）。
    private enum AccountSheet: Identifiable {
        case achievements, avatar, showcase
        var id: Self { self }
    }
    @State private var activeSheet: AccountSheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            identity
            badgesSection
        }
        // 不限宽：资料/徽章行左右缘与卡片 16pt 内边距对齐。
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(accountGround, in: RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous))
        .overlay {
            // 纯装饰描边盖在整卡上：明确不吃点击，免得挡住卡内头像 / 成就入口。
            RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous)
                .strokeBorder(STVTheme.cardBorder, lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            // 唯一进入「个人资料与展示设置」的入口：右上角原生小箭头（热区 44pt）。
            Button {
                DS.tick()
                activeSheet = .showcase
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
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .achievements:
                AchievementsView()
            case .avatar:
                // 小窗口 / 底部卡片，不铺满全屏、不透明穿透背景。
                AvatarEditorSheet()
            case .showcase:
                ProfileShowcaseSheet()
            }
        }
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

    /// 第一行：昵称放大加粗 + 会员状态 pill（头像旁，昵称右侧）。
    /// 编辑入口只留卡片右上角箭头（进展示设置改昵称/会员状态等），不再叠铅笔。
    private var nameRow: some View {
        HStack(alignment: .center, spacing: 8) {
            nicknameText
            if store.memberEnabled {
                MemberStatusPill(text: store.memberText, icon: store.memberIcon, color: store.memberColor)
                    .accessibilityIdentifier("profile.memberStatus")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    // MARK: 标签行（生日星座 / MBTI / 个性标签，只读；「已使用 N 天」与观影报告重复，已删）

    /// 纯文字段：生日+星座一段、MBTI 一段、每个个性标签一段，各受显示开关控制。
    private var tagSegments: [String] {
        var segments: [String] = []
        var birth: [String] = []
        if store.showBirthdayDate, let day = store.birthdayText { birth.append(day) }
        if store.showZodiac, let zodiac = store.zodiac { birth.append(zodiac) }
        if !birth.isEmpty { segments.append(birth.joined(separator: " ")) }
        if store.showMBTI, let mbti = store.mbti { segments.append(mbti) }
        segments.append(contentsOf: store.tags)
        return segments
    }

    /// 标签行：不要胶囊底，纯文字 + 分隔点（如「2004-01-02 摩羯座 · INTP」），
    /// 与签名同层级弱化显示；左缘与昵称/签名对齐，无内容时整行不渲染。
    @ViewBuilder private var tagRow: some View {
        if !tagSegments.isEmpty {
            Text(tagSegments.joined(separator: " · "))
                .dsFont(12, role: .body)
                .foregroundStyle(STVTheme.textTertiary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("profile.tagRow")
        }
    }

    // MARK: 佩戴徽章区（头像下方左对齐，无分割线、无「佩戴徽章 · 共 N 枚」说明行）

    /// 徽章行开关只管左侧佩戴徽章；成就入口恒在右侧（开关副标题承诺「只留成就入口」，
    /// 旧实现关掉开关连入口一起藏，成就页就没了入口）。
    private var badgesSection: some View {
        HStack(alignment: .center, spacing: 8) {
            if store.showBadgeRow {
                if center.wornBadges.isEmpty {
                    Text("还没有佩戴徽章，在展示设置里挑几枚戴上")
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.textTertiary)
                        .lineLimit(2)
                } else {
                    // 左对齐排，放不下才横滑（右缘渐隐提示可滑）。
                    // 横滑区不抢宽：成就入口 fixedSize + 高 layoutPriority 恒完整露出可点。
                    ViewThatFits(in: .horizontal) {
                        medalRow
                        ScrollView(.horizontal, showsIndicators: false) {
                            medalRow
                                .padding(.horizontal, 1)
                        }
                        .mask(
                            LinearGradient(stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: 0.92),
                                .init(color: .clear, location: 1)
                            ], startPoint: .leading, endPoint: .trailing)
                        )
                    }
                    .padding(.vertical, 1)
                }
            }
            Spacer(minLength: 8)
            achievementEntry
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("profile.pinnedBadges")
    }

    private var medalRow: some View {
        // mini 30pt：资料卡从属元素（头像 72pt），不喧宾夺主；成就页仍 regular 52。
        HStack(spacing: 10) {
            ForEach(center.wornBadges) { spec in
                BadgeMedal(spec: spec, tier: .mini, lit: true, showsLock: false, worn: true)
                    .accessibilityLabel(spec.name)
            }
        }
    }

    /// 成就入口：嵌入预览时只展示数字不跳转，避免弹窗里再套弹窗。
    @ViewBuilder private var achievementEntry: some View {
        let label = HStack(spacing: 2) {
            Text("成就 \(center.unlockedCount)")
                .font(.stv(DS.FontSize.footnote, weight: .semibold))
                .monospacedDigit()
            Image(systemName: "chevron.right")
                .font(.stv(10, weight: .semibold))
        }
        .foregroundStyle(STVTheme.textSecondary)
        // 热区补到 44pt 高、左侧多 8pt：旧版只有文字本身那一条窄带，手指很容易点空。
        .padding(.leading, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        if embedded {
            label
        } else {
            Button {
                DS.tick()
                activeSheet = .achievements
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityLabel("成就 \(center.unlockedCount)，点按查看成就墙")
            .accessibilityIdentifier("profile.achievements")
        }
    }

    // MARK: Avatar

    private var avatar: some View {
        Button {
            DS.tick()
            activeSheet = .avatar
        } label: {
            // 头像右下角不再叠小相机；点头像本身进编辑页换图。
            AvatarView(size: 72)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("编辑头像")
        .accessibilityIdentifier("profile.avatar")
    }
}

/// 个性标签编辑：新增 / 改名 / 删除，1～12 字、自动去重。
/// 走统一 AppModalContainer + 内容高 detent（与账号管理类弹窗同规格）：
/// 旧版自带 NavigationStack + ScrollView 且没给 detent，默认撑满大半屏，
/// 内容只有一两行也占一大块；自带 ScrollView 还会让量高量到视口高、detent 收不下来。
struct TagsEditorSheet: View {
    @ObservedObject private var store = LocalProfileStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var editing: String?
    @State private var toast: String?
    @State private var contentHeight: CGFloat = ContentSizedSheet.initialHeight

    private var canAdd: Bool {
        let v = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty, v.count <= LocalProfileStore.tagLimit else { return false }
        if let editing {
            // 改名不占新名额：标签满 8 个也能改（旧版保存恒灰）。
            return v == editing || !store.tags.contains(v)
        }
        return !store.tags.contains(v) && store.tags.count < LocalProfileStore.maxTags
    }

    var body: some View {
        AppModalContainer(
            title: "个性标签",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    TextField(editing == nil ? "新标签（1～12 字）" : "修改标签", text: $draft)
                        .font(.stv(15))
                        .foregroundStyle(STVTheme.textPrimary)
                        .padding(.horizontal, DS.Space.md)
                        .frame(height: 42)
                        .background(STVTheme.glassBackground, in: Capsule())
                        .submitLabel(.done)
                        .onSubmit { commit() }
                        .accessibilityIdentifier("profile.tags.input")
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
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, DS.Space.xs)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.tags, id: \.self) { tag in
                            HStack(spacing: 10) {
                                Text(tag)
                                    .font(.stv(15))
                                    .foregroundStyle(STVTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Button {
                                    editing = tag
                                    draft = tag
                                } label: {
                                    Text("改名")
                                        .font(.stv(12, weight: .medium))
                                        .foregroundStyle(STVTheme.accentPrimary)
                                        .frame(minWidth: 44, minHeight: 32)
                                        .contentShape(Rectangle())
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
                                        .frame(minWidth: 36, minHeight: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("删除标签 \(tag)")
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 14)
                            if tag != store.tags.last {
                                Hairline().padding(.leading, 14)
                            }
                        }
                    }
                    .dsCard(DS.Radius.lg)
                }
            }
            .padding(16)
            // chrome = AppModalContainer 标题栏 52 + 分隔线 + 底部留白 28 + 外边距 16。
            // 标签增删后内容高变化，detent 跟着收放；保留 .large 可拖满（键盘 / 大字号时用）。
            .contentSizedSheetHeight($contentHeight, chrome: 97)
        }
        .presentationDetents([.height(contentHeight), .large])
        .presentationDragIndicator(.hidden)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { DS.endEditing() }
            }
        }
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: DS.Metric.toastSheetBottom)
        .accessibilityIdentifier("profile.tags.editor")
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
    @Environment(\.stvCardOpacity) private var cardOpacity
    /// true = 只画「账号管理」卡里的一行（自带弹窗），不再单独占一张卡。
    var rowStyle = false
    @ObservedObject private var store = LocalProfileStore.shared
    @StateObject private var status = DiscoverStatusStore()
    @State private var signed: [String: Bool] = [:]
    @State private var loginPlatform: DiscoverPlatform?
    @State private var showManage = false
    @State private var toast: String?

    /// 数有账号体系的平台（免登录平台的可选登录也算）；本地平台与
    /// TVBox（片源管理、无账号）不进分母。
    private var total: Int {
        DiscoverPlatform.all.filter { $0.offersOptionalLogin && $0.mode != "tvbox" }.count
    }
    private var signedCount: Int {
        DiscoverPlatform.all.filter {
            $0.offersOptionalLogin && $0.mode != "tvbox" && signed[$0.mode] == true
        }.count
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
        .presentationDetents([.fraction(0.60), .large])
        .sheet(item: $loginPlatform) { platform in
            CoreLoginSheet(platform: platform)
                .onDisappear { Task { await refreshAuth() } }
        }
    }

    private func platformTile(_ platform: DiscoverPlatform) -> some View {
        let isSigned = signed[platform.mode] ?? false
        let linked = status.state(for: platform) != .notLinked
        return Button {
            // 所有平台都可点：免登录平台进可选登录（扫码同步），已登录进
            // 添加/管理，内核不支持登录的平台在登录页给诚实说明，不再无反应。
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
                Text(isSigned ? "已登录 · 点此管理"
                         : status.state(for: platform) == .notInstalled ? "需安装插件"
                         : platform.isLocal ? "本地平台 · 无账号"
                         : platform.mode == "tvbox" ? "片源管理 · 无账号"
                         : !linked ? "未内置"
                         : (platform.mode == "hongguo" || platform.mode == "renren")
                             ? "免登录可用 · 可选登录同步" : "点此登录")
                    .dsFont(11, relativeTo: .caption2)
                    .foregroundStyle(isSigned ? STVTheme.ok : STVTheme.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(STVTheme.card(opacity: cardOpacity), in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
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

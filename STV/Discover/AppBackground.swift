import SwiftUI
import UIKit
import PhotosUI
import CoreImage
import ImageIO

/// 自定义背景：从相册挑一张图，铺在整个 App 底下（模糊 + 压暗可调）。
/// 图片存在 Application Support/STVBackground.jpg，参数存 UserDefaults。
final class AppBackgroundStore: ObservableObject {
    static let shared = AppBackgroundStore()

    /// 供 `STVTheme.bg` 这种非隔离上下文同步判断，避免每帧读单例状态。
    nonisolated(unsafe) static var isActive = false

    static let enabledKey = "stv.bg.enabled"
    static let blurKey = "stv.bg.blur"
    static let dimKey = "stv.bg.dim"
    /// 「浅色/深色共用一张图」：管图片的使用方式，和「启用背景」是两个独立开关。
    static let sharedKey = "stv.bg.shared"
    /// 打开共用时被覆盖的那张图的备份属于哪个模式（"light"/"dark"）；
    /// 备份图本体存在同目录 STVBackgroundSharedBackup.jpg，重启后仍可恢复。
    static let sharedBackupSchemeKey = "stv.bg.sharedBackupScheme"
    static let cardOpacityKey = "stv.bg.cardOpacity"

    @Published private(set) var lightImage: UIImage?
    @Published private(set) var darkImage: UIImage?
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            refreshActive()
            if enabled { AchievementCenter.shared.note("decor.background") }
        }
    }
    /// 模糊 / 压暗：拖动时只更新数值，等停手 0.22s 才落盘并重算预渲染图，
    /// 避免每帧写 UserDefaults、每帧重建整屏模糊。
    @Published var blur: Double {
        didSet { scheduleRender() }
    }
    @Published var dim: Double {
        didSet { scheduleRender() }
    }
    /// 共用一张图：开=深浅都用同一张，关=各自独立。切换它只改「图片怎么用」，不动启用状态。
    /// 这里只落盘：打开时以哪张为准、被覆盖图备份、关闭时恢复，都走
    /// `enableShared(keeping:)` / `disableShared()`，避免开关一拨就无确认覆盖另一模式原图。
    @Published var sharedImage: Bool {
        didSet { UserDefaults.standard.set(sharedImage, forKey: Self.sharedKey) }
    }

    /// 卡片背景不透明度（背景开启时生效）：全站卡片统一走 STVTheme.card 这一档，
    /// 不再各页写死不同 alpha 导致透明度不一致。
    @Published var cardOpacity: Double {
        didSet {
            let v = min(max(cardOpacity, 0.25), 1)
            if v != cardOpacity { cardOpacity = v; return }
            UserDefaults.standard.set(v, forKey: Self.cardOpacityKey)
        }
    }

    /// 预渲染好的「模糊 + 压暗」合成图：滚动、切页、开弹窗时不再实时模糊。
    @Published private(set) var renderedLight: UIImage?
    @Published private(set) var renderedDark: UIImage?
    private let renderQueue = DispatchQueue(label: "stv.bg.render", qos: .userInitiated)
    private var renderWork: DispatchWorkItem?
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private static var dirURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    private static func fileURL(_ scheme: ColorScheme) -> URL? {
        dirURL?.appendingPathComponent(scheme == .dark ? "STVBackgroundDark.jpg" : "STVBackgroundLight.jpg")
    }

    /// 底层实际显示的那张（已含模糊与压暗）；还没渲染好时先用另一模式兜底。
    func renderedImage(for scheme: ColorScheme) -> UIImage? {
        scheme == .dark ? (renderedDark ?? renderedLight) : (renderedLight ?? renderedDark)
    }

    /// 浅色/深色没分别设置时，另一模式的图兜底，避免出现「开了背景却空白」。
    func resolvedImage(for scheme: ColorScheme) -> UIImage? {
        scheme == .dark ? (darkImage ?? lightImage) : (lightImage ?? darkImage)
    }

    /// 该模式自己存的那张（不含兜底）。
    func ownImage(for scheme: ColorScheme) -> UIImage? {
        scheme == .dark ? darkImage : lightImage
    }

    /// 当前显示的是另一模式的图兜底时，返回来源模式；有自己的图或都没图时为 nil。
    func fallbackSource(for scheme: ColorScheme) -> ColorScheme? {
        guard ownImage(for: scheme) == nil else { return nil }
        let other: ColorScheme = scheme == .dark ? .light : .dark
        return ownImage(for: other) == nil ? nil : other
    }

    private static var backupURL: URL? {
        dirURL?.appendingPathComponent("STVBackgroundSharedBackup.jpg")
    }

    /// 已备份的被覆盖图属于哪个模式；无备份为 nil。供设置页副标题说明「关闭后恢复原图」。
    var sharedBackupScheme: ColorScheme? {
        switch UserDefaults.standard.string(forKey: Self.sharedBackupSchemeKey) {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }

    /// 打开共用（保留 `keeping` 模式的图）是否会覆盖另一模式一张不同的图。
    /// 只有这种情形才需要先弹确认；只有一张图、或两张本就相同，打开共用不丢任何东西。
    func sharedOverwriteNeeded(keeping scheme: ColorScheme) -> Bool {
        let other: ColorScheme = scheme == .dark ? .light : .dark
        guard ownImage(for: scheme) != nil, ownImage(for: other) != nil else { return false }
        return imagesDiffer(.light, .dark)
    }

    /// 深浅两份存图是否不同：优先比磁盘文件字节（同图写两份字节一致），
    /// 文件缺失时退回内存图重编码比较。
    private func imagesDiffer(_ a: ColorScheme, _ b: ColorScheme) -> Bool {
        if let ua = Self.fileURL(a), let ub = Self.fileURL(b),
           let da = try? Data(contentsOf: ua), let db = try? Data(contentsOf: ub) {
            return da != db
        }
        return ownImage(for: a)?.jpegData(compressionQuality: 0.9)
            != ownImage(for: b)?.jpegData(compressionQuality: 0.9)
    }

    /// 打开共用：以当前编辑模式（`keeping`）的图为共用图写满两份；
    /// 另一模式若有不同的图，先持久化备份（文件 + Defaults 记模式），关闭共用时恢复。
    /// 当前模式没图时用另一模式的图共用，不覆盖任何东西、不留备份。
    func enableShared(keeping scheme: ColorScheme) {
        guard !sharedImage else { return }
        let other: ColorScheme = scheme == .dark ? .light : .dark
        guard let source = ownImage(for: scheme) ?? ownImage(for: other) else {
            sharedImage = true
            return
        }
        if ownImage(for: scheme) != nil, let overwritten = ownImage(for: other),
           imagesDiffer(scheme, other) {
            saveBackup(overwritten, scheme: other)
        } else {
            // 无覆盖发生：清掉可能残留的旧备份，避免日后关闭共用时复活一张过期图。
            clearBackup()
        }
        write(source, to: .light)
        write(source, to: .dark)
        lightImage = source
        darkImage = source
        renderedLight = source
        renderedDark = source
        sharedImage = true
        refreshActive()
        scheduleRender()
    }

    /// 关闭共用：恢复打开共用时被覆盖的那张图（若有备份），其余保持共用图。
    func disableShared() {
        guard sharedImage else { return }
        sharedImage = false
        restoreBackupIfNeeded()
        refreshActive()
        scheduleRender()
    }

    private func saveBackup(_ image: UIImage, scheme: ColorScheme) {
        guard let url = Self.backupURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = image.jpegData(compressionQuality: 0.9) { try? data.write(to: url, options: .atomic) }
        UserDefaults.standard.set(scheme == .dark ? "dark" : "light", forKey: Self.sharedBackupSchemeKey)
    }

    private func clearBackup() {
        if let url = Self.backupURL { try? FileManager.default.removeItem(at: url) }
        UserDefaults.standard.removeObject(forKey: Self.sharedBackupSchemeKey)
    }

    /// 把备份图写回它原来的模式并清备份；备份文件损坏/丢失时只清记录，不动现有图。
    private func restoreBackupIfNeeded() {
        guard let scheme = sharedBackupScheme else { return }
        defer { clearBackup() }
        guard let url = Self.backupURL, let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else { return }
        write(image, to: scheme)
        if scheme == .dark {
            darkImage = image
            renderedDark = image
        } else {
            lightImage = image
            renderedLight = image
        }
    }

    private init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: Self.enabledKey) as? Bool ?? false
        let savedBlur = d.object(forKey: Self.blurKey) as? Double ?? 0
        blur = min(max(savedBlur, 0), 30)
        let savedDim = d.object(forKey: Self.dimKey) as? Double ?? 0.18
        dim = min(max(savedDim, 0), 0.8)
        sharedImage = d.object(forKey: Self.sharedKey) as? Bool ?? false
        cardOpacity = min(max(d.object(forKey: Self.cardOpacityKey) as? Double ?? 0.72, 0.25), 1)
        migrateLegacyImageIfNeeded()
        for scheme in [ColorScheme.light, .dark] {
            guard let url = Self.fileURL(scheme), let data = try? Data(contentsOf: url) else { continue }
            let img = UIImage(data: data)
            if scheme == .dark { darkImage = img } else { lightImage = img }
        }
        // 共用已关却还留着备份（关闭共用中途被杀、或备份恢复只带回了备份文件）：
        // 把被覆盖图恢复回去，不让它永久躺在备份文件里。
        if !sharedImage { restoreBackupIfNeeded() }
        // 自检：开关是开的、但图片读不出来（文件丢了/损坏），不能留一个「显示已开启却没背景」的假成功。
        if enabled && !hasImage {
            enabled = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
        }
        refreshActive()
        scheduleRender()
    }

    /// 旧版本只有一张 `STVBackground.jpg`；升级后浅/深两套都空时把它继承过来，
    /// 否则用户会看到「开关还是开的，但背景没了」。
    private func migrateLegacyImageIfNeeded() {
        guard let dir = Self.dirURL else { return }
        let legacy = dir.appendingPathComponent("STVBackground.jpg")
        guard FileManager.default.fileExists(atPath: legacy.path) else { return }
        let hasAny = [ColorScheme.light, .dark].contains { scheme in
            guard let url = Self.fileURL(scheme) else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
        guard !hasAny, let data = try? Data(contentsOf: legacy), let image = UIImage(data: data) else { return }
        write(image, to: .light)
        write(image, to: .dark)
    }

    var hasImage: Bool { lightImage != nil || darkImage != nil }

    /// 备份恢复后重读卡片透明度（其余背景参数不进备份，不在此重读）。
    func reloadFromDefaults() {
        let v = min(max(UserDefaults.standard.object(forKey: Self.cardOpacityKey) as? Double ?? 0.72, 0.25), 1)
        if cardOpacity != v { cardOpacity = v }
    }

    /// 给某个颜色模式设置背景图；`shared` 为真时两个模式共用同一张。
    func setImage(_ image: UIImage, scheme: ColorScheme, shared: Bool = false) {
        // 原图先压到长边 1600px：既够整屏显示，又不让两张原图以几千万像素常驻内存。
        let image = Self.downscaled(image)
        let reallyShared = shared || sharedImage
        // 共用状态下换了新图：新图就是新的共用图，旧的被覆盖备份不再恢复，清掉。
        // 非共用时若正好重设了备份所属模式，也清掉，避免过期备份日后复活。
        if reallyShared || sharedBackupScheme == scheme { clearBackup() }
        if reallyShared {
            write(image, to: .light)
            write(image, to: .dark)
            lightImage = image
            darkImage = image
        } else if scheme == .dark {
            // 只写深色那一份，浅色图必须保留，否则「分别设置」会互相覆盖。
            write(image, to: .dark)
            darkImage = image
        } else {
            write(image, to: .light)
            lightImage = image
        }
        // 立刻生效：先把原图当临时渲染图铺上（模糊/压暗合成随后替换），
        // 不等 0.22s 防抖 + 合成才显现，避免「启用后没反应、切页才出现」。
        if reallyShared {
            renderedLight = image
            renderedDark = image
        } else if scheme == .dark {
            renderedDark = image
        } else {
            renderedLight = image
        }
        // 不自动改启用状态：关着选图只存图，是否开启由用户拨开关（设置页会 toast 说明）。
        refreshActive()
        scheduleRender()
    }

    private func write(_ image: UIImage, to scheme: ColorScheme) {
        guard let url = Self.fileURL(scheme) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = image.jpegData(compressionQuality: 0.9) { try? data.write(to: url, options: .atomic) }
    }

    func removeImage(scheme: ColorScheme? = nil) {
        // 共用状态下深浅是同一张：移除必须两份一起删（含被覆盖备份），
        // 只删当前模式会让另一份兜底显示同一张图，画面和开关都像没删。
        let removeAll = scheme == nil || sharedImage
        if removeAll {
            lightImage = nil
            darkImage = nil
            renderedLight = nil
            renderedDark = nil
            if let l = Self.fileURL(.light) { try? FileManager.default.removeItem(at: l) }
            if let dk = Self.fileURL(.dark) { try? FileManager.default.removeItem(at: dk) }
            clearBackup()
        } else if let scheme {
            if let url = Self.fileURL(scheme) { try? FileManager.default.removeItem(at: url) }
            if scheme == .dark {
                darkImage = nil
                renderedDark = nil
            } else {
                lightImage = nil
                renderedLight = nil
            }
        }
        if !hasImage {
            // 没图了两个开关一起落下，画面与开关状态立即一致，不留「已开启」假象。
            enabled = false
            if sharedImage { sharedImage = false }
        }
        refreshActive()
        scheduleRender()
    }

    // MARK: 预渲染（模糊 + 压暗一次算好）

    /// 停手 0.22s 后再重建；连续拖动会被不断取消，只算最后一次。
    private func scheduleRender() {
        renderWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rebuildRendered() }
        renderWork = work
        renderQueue.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    private func rebuildRendered() {
        let b = blur
        let dm = dim
        DispatchQueue.main.async {
            UserDefaults.standard.set(b, forKey: Self.blurKey)
            UserDefaults.standard.set(dm, forKey: Self.dimKey)
        }
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            guard let source = (scheme == .dark ? (darkImage ?? lightImage) : (lightImage ?? darkImage)) else {
                DispatchQueue.main.async { [weak self] in
                    if scheme == .dark { self?.renderedDark = nil } else { self?.renderedLight = nil }
                }
                continue
            }
            // 浅色模式压暗弱一点，避免整屏发灰。
            let composed = Self.compose(source, blur: b, dim: dm * (scheme == .dark ? 1.0 : 0.8))
            DispatchQueue.main.async { [weak self] in
                if scheme == .dark { self?.renderedDark = composed } else { self?.renderedLight = composed }
            }
        }
    }

    private static func compose(_ image: UIImage, blur: Double, dim: Double) -> UIImage? {
        guard let ci = CIImage(image: image) else { return nil }
        var out = ci
        if blur > 0.2 {
            // 半径按「图宽 / 屏宽」折算，缩放过的图和大图观感一致。
            let radius = blur * max(1, image.size.width / 400)
            out = ci.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: ci.extent)
        }
        if dim > 0.001 {
            let overlay = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: dim)).cropped(to: ci.extent)
            out = overlay.composited(over: out)
        }
        guard let cg = ciContext.createCGImage(out, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg, scale: image.scale, orientation: image.imageOrientation)
    }

    /// 从相册数据降采样读图：ImageIO 直接出长边 ≤1600 的缩略图并修正 EXIF 方向，
    /// 不全图 decode。失败返回 nil（设置页 toast 提示换图），不用全图解码兜底冒 OOM 险。
    static func downsampledImage(from data: Data, maxPixel: CGFloat = 1600) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    /// 长边超限就等比缩小（存在磁盘上的也是缩小后的图）。
    private static func downscaled(_ image: UIImage, maxPixel: CGFloat = 1600) -> UIImage {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        let longest = max(w, h)
        guard longest > maxPixel, longest > 0 else { return image }
        let ratio = maxPixel / longest
        let target = CGSize(width: max(1, (w * ratio).rounded()), height: max(1, (h * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private func refreshActive() {
        Self.isActive = enabled && hasImage
        // 选了「智能高亮」时，背景换图要让高亮色跟着重算。
        // 注意：本店可能正是在 `AppAccentStore.init` 里被带起来的（它要读背景图算主色），
        // 此时同步回调 `AppAccentStore.shared` 会重入未初始化完的静态单例并直接崩溃，
        // 所以延后一拍，并且只在强调色店已经初始化完成时才回调。
        DispatchQueue.main.async {
            guard AppAccentStore.isBootstrapped else { return }
            AppAccentStore.shared.refreshSmartIfSelected()
        }
    }
}

/// 铺在最底层的背景图，只有开启并有图时才画。
/// 层级顺序固定：图片 → 模糊 → 压暗（随浅/深色调整）→ 页面内容。
struct AppBackgroundLayer: View {
    @ObservedObject private var store = AppBackgroundStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            if store.enabled, let image = store.renderedImage(for: scheme) ?? store.resolvedImage(for: scheme) {
                // 已经是「模糊 + 压暗」合成好的图：这里只负责铺满，不再实时模糊。
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .transition(.opacity)
                    .animation(.easeOut(duration: 0.25), value: store.enabled)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 设置 - 外观与背景 里的「自定义背景」面板。
struct AppBackgroundSettingsView: View {
    @ObservedObject private var store = AppBackgroundStore.shared
    @Environment(\.colorScheme) private var scheme
    @State private var pickerItem: PhotosPickerItem?
    @State private var busy = false
    @State private var cropItem: BackgroundCropItem?
    @State private var showSharedConfirm = false
    @State private var toast: String?
    @State private var toastIcon = "checkmark.circle.fill"
    // 只编辑当前模式的背景：浅色模式改浅色图，深色模式改深色图，不跨模式编辑。
    private var editScheme: ColorScheme { scheme }
    private var editDark: Bool { scheme == .dark }
    private var otherDark: Bool { !editDark }

    /// 共用开关不能直绑 store：打开且会覆盖另一模式不同的图时，先弹确认说明覆盖方向，
    /// 确认后以当前编辑模式的图为共用图（被覆盖图备份，关闭时恢复）；关闭直接恢复备份。
    private var sharedBinding: Binding<Bool> {
        Binding(
            get: { store.sharedImage },
            set: { on in
                if on {
                    if store.sharedOverwriteNeeded(keeping: editScheme) {
                        showSharedConfirm = true
                    } else {
                        store.enableShared(keeping: editScheme)
                    }
                } else {
                    let backup = store.sharedBackupScheme
                    store.disableShared()
                    if let backup {
                        showToast("已关闭共用，\(backup == .dark ? "深色" : "浅色")背景图已恢复原图")
                    }
                }
            }
        )
    }

    private func showToast(_ message: String, icon: String = "checkmark.circle.fill") {
        toastIcon = icon
        toast = message
    }

    private var removeTitle: String {
        if store.sharedImage { return "移除共用背景图（浅色与深色一起移除）" }
        if store.ownImage(for: editScheme) != nil {
            return "移除\(editDark ? "深色" : "浅色")背景图"
        }
        // 兜底显示中：删的是来源模式那张，文案说清。
        return "移除\(otherDark ? "深色" : "浅色")背景图（当前兜底显示）"
    }

    private var sharedSubtitle: String {
        if store.sharedImage {
            if let backup = store.sharedBackupScheme {
                return "两种外观共用一张图，关闭后恢复原\(backup == .dark ? "深色" : "浅色")图"
            }
            return "两种外观使用同一张背景，只需选一次"
        }
        return "浅色和深色各用一张，按当前外观自动切换"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            preview

            // 顺序按约定：「启用自定义背景」在上，「浅色/深色共用一张图」在下一行。
            Toggle(isOn: $store.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用自定义背景")
                        .font(.stv(15, weight: .medium))
                        .foregroundStyle(STVTheme.text)
                    Text(store.hasImage ? "已选好背景图，可随时开关" : "先选一张图片，开关才会亮起")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
            .tint(STVTheme.accent)
            .disabled(!store.hasImage)

            Toggle(isOn: sharedBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("浅色/深色共用一张图")
                        .font(.stv(14, weight: .medium))
                        .foregroundStyle(STVTheme.text)
                    Text(sharedSubtitle)
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
            .tint(STVTheme.accent)
            .disabled(!store.enabled)
            .opacity(store.enabled ? 1 : 0.45)

            if store.enabled && !store.hasImage {
                // 不该出现：开关开着却没有可用图片。这里直接把真实状态说清楚，才不让人以为设置生效了。
                Text("开关已开启但没有可用的背景图，请先选择一张图片。")
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.accentWarm)
            }

            PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                Group {
                    if busy {
                        HStack(spacing: 8) {
                            DSSpinner(size: 18, tint: STVTheme.onAccent)
                            Text("正在载入…")
                        }
                    } else {
                        // 文案按本模式自己的图判断：兜底显示另一模式图时，本模式仍是「选一张」。
                        Label(store.ownImage(for: editScheme) == nil ? "为\(editDark ? "深色" : "浅色")选一张图" : "更换\(editDark ? "深色" : "浅色")背景图", systemImage: "photo.on.rectangle.angled")
                    }
                }
                .font(.stv(15, weight: .medium))
                .foregroundStyle(STVTheme.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(STVTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            // 选图不跟随「启用」置灰：第一次必须先选到图，开关才会亮，否则会卡死。
            .disabled(busy)

            if let current = store.resolvedImage(for: editScheme) {
                Button {
                    DS.tick()
                    cropItem = BackgroundCropItem(image: current)
                } label: {
                    Label("调整裁剪", systemImage: "crop")
                        .font(.stv(15, weight: .medium))
                        .foregroundStyle(STVTheme.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(STVTheme.glass, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile.background.crop")
            }

            slider("模糊", value: $store.blur, range: 0...30)
                .disabled(!store.enabled)
                .opacity(store.enabled ? 1 : 0.45)
            slider("压暗", value: $store.dim, range: 0...0.8)
                .disabled(!store.enabled)
                .opacity(store.enabled ? 1 : 0.45)
            slider("卡片透明度", value: $store.cardOpacity, range: 0.25...1)
                .disabled(!store.enabled)
                .opacity(store.enabled ? 1 : 0.45)

            if store.resolvedImage(for: editScheme) != nil {
                Button(role: .destructive) {
                    // 共用时 store 两份一起删；本模式没图、靠另一模式兜底时删来源那份，
                    // 不留一个点了没反应的按钮。
                    let target = store.ownImage(for: editScheme) != nil
                        ? editScheme
                        : (store.fallbackSource(for: editScheme) ?? editScheme)
                    store.removeImage(scheme: target)
                    showToast(store.hasImage ? "已移除背景图" : "已移除背景图，自定义背景已关闭",
                              icon: "trash")
                } label: {
                    Text(removeTitle)
                        .font(.stv(15, weight: .medium))
                        .foregroundStyle(STVTheme.accentWarm)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(STVTheme.glass, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .sheet(item: $cropItem) { item in
            BackgroundCropEditor(source: item.image) { cropped in
                store.setImage(cropped, scheme: editScheme, shared: store.sharedImage)
                if !store.enabled {
                    showToast("裁剪已保存，背景未开启，可打开上方开关启用")
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
        }
        .background(STVTheme.card(opacity: store.cardOpacity), in: RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            busy = true
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                // ImageIO 降采样直出 1600：48MP 原图全 decode 峰值约 192MB，有被杀风险。
                let image = data.flatMap { AppBackgroundStore.downsampledImage(from: $0) }
                await MainActor.run {
                    if let image {
                        // 选图不自动开启：关着选只存图，并明确提示还没启用。
                        store.setImage(image, scheme: editScheme, shared: store.sharedImage)
                        if store.enabled {
                            showToast("背景图已更新")
                        } else {
                            showToast("已保存，背景未开启，可打开上方开关启用")
                        }
                    } else {
                        showToast("图片加载失败，请换一张试试", icon: "exclamationmark.triangle.fill")
                    }
                    busy = false
                    pickerItem = nil
                }
            }
        }
        .alert("共用一张图？", isPresented: $showSharedConfirm) {
            Button("以\(editDark ? "深色" : "浅色")图共用") {
                store.enableShared(keeping: editScheme)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将以当前\(editDark ? "深色" : "浅色")背景图作为共用图，覆盖\(otherDark ? "深色" : "浅色")背景图。被覆盖的\(otherDark ? "深色" : "浅色")图会保留备份，关闭共用时自动恢复。")
        }
        .dsToast($toast, icon: toastIcon, bottom: DS.Metric.toastSheetBottom)
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .fill(STVTheme.surface(opacity: store.cardOpacity))
            if let image = store.resolvedImage(for: editScheme), store.hasImage {
                // 完整显示整张图（scaledToFit 不裁切），预览的是正在编辑的那一套。
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: store.enabled ? store.blur * 0.6 : 0)
                    .overlay(Color.black.opacity(store.enabled ? store.dim : 0))
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        // 本模式没图、显示的是另一模式的图兜底：角标明来源，免得以为这张就是本模式的。
                        if let source = store.fallbackSource(for: editScheme) {
                            Text("来自\(source == .dark ? "深色" : "浅色")模式 · 兜底显示")
                                .font(.stv(11, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, DS.Space.sm)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.45), in: Capsule())
                                .padding(8)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        // 卡片样本压在预览图上实时跟随滑杆：设置卡本身坐在不透明弹窗表面上，
                        // 透明度变化几乎看不出来，用户会以为滑杆不起作用；样本让效果当场可见。
                        VStack(alignment: .leading, spacing: 2) {
                            Text("卡片预览")
                                .font(.stv(12, weight: .semibold))
                                .foregroundStyle(STVTheme.text)
                            Text("透明度 \(Int((store.cardOpacity * 100).rounded()))%")
                                .font(.stv(11))
                                .foregroundStyle(STVTheme.secondary)
                        }
                        .padding(.horizontal, DS.Space.md)
                        .padding(.vertical, 8)
                        .background(STVTheme.card(opacity: store.cardOpacity),
                                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                            .strokeBorder(STVTheme.cardBorder, lineWidth: 0.7))
                        .padding(8)
                        .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Label("调整裁剪", systemImage: "crop")
                            .font(.stv(11, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, DS.Space.sm)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.45), in: Capsule())
                            .padding(8)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .onTapGesture {
                        DS.tick()
                        cropItem = BackgroundCropItem(image: image)
                    }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.stv(22, weight: .regular))
                        .foregroundStyle(STVTheme.tertiary)
                    Text(store.hasImage ? "背景已关闭" : "还没有背景图")
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
        }
        // 固定预览高度：只给 min/max 时 ZStack 高度会被内容压成细条，整图显示不全。
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .clipped()
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.stv(14)).foregroundStyle(STVTheme.secondary)
                Spacer()
                Text(String(format: "%.0f", value.wrappedValue.scaled(to: range)))
                    .font(.stv(12)).monospacedDigit()
                    .foregroundStyle(STVTheme.tertiary)
            }
            Slider(value: value, in: range)
                .tint(STVTheme.accent)
        }
    }
}

// MARK: - 背景裁剪编辑

/// 裁剪弹窗的入参快照：打开时定格当前模式的原图，编辑期间 store 变化不影响它。
private struct BackgroundCropItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// 在现有背景图基础上调整裁剪：框的宽高比 = 整屏宽高比（背景实际显示比例），
/// 双指缩放（下限刚好铺满框、上限 4 倍）、拖动平移（不露空白边），
/// 另有旋转 90° / 水平翻转 / 重置。确认时把变换烘焙进像素后回调，
/// 编辑的是原图本身，模糊/压暗不烘焙（仍由预渲染 compose 处理）。
/// 注意是破坏性裁剪：再次编辑基于已裁剪的图，框外内容不再保留。
struct BackgroundCropEditor: View {
    let source: UIImage
    var onConfirm: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss
    /// 已烘焙旋转/翻转、方向修正后的编辑图（缩放/平移只在显示层，不动像素）。
    @State private var displayImage: UIImage
    @State private var quarterTurns = 0
    @State private var flipped = false
    /// 相对「刚好铺满裁剪框」的缩放倍数，1...4。
    @State private var zoom: CGFloat = 1
    /// 图片中心相对裁剪框中心的位移（pt）。
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize?
    @State private var zoomStart: CGFloat?
    @State private var lastBoxSize: CGSize = .zero

    init(source: UIImage, onConfirm: @escaping (UIImage) -> Void) {
        self.source = source
        self.onConfirm = onConfirm
        _displayImage = State(initialValue: source.orientedUp())
    }

    /// 裁剪框高/宽 = 整屏高/宽。
    private var cropAspect: CGFloat {
        let bounds = UIScreen.main.bounds
        guard bounds.width > 1 else { return 2 }
        return bounds.height / bounds.width
    }

    var body: some View {
        AppModalContainer(
            title: "调整裁剪",
            cancelTitle: "取消",
            confirmTitle: "完成",
            onCancel: { dismiss() },
            onConfirm: {
                if let cropped = bake() { onConfirm(cropped) }
                dismiss()
            }
        ) {
            VStack(spacing: 14) {
                cropArea
                HStack(spacing: 10) {
                    toolButton("旋转", icon: "rotate.right") { rotate() }
                    toolButton("翻转", icon: "arrow.left.and.right") { flip() }
                    toolButton("重置", icon: "arrow.counterclockwise") { reset() }
                }
                Text("双指缩放、拖动平移，框内就是整屏背景的显示范围")
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.tertiary)
            }
            .padding(16)
        }
    }

    private var cropArea: some View {
        GeometryReader { geo in
            let box = boxSize(in: geo.size)
            let disp = displaySize(box: box)
            ZStack {
                Color.black
                Image(uiImage: displayImage)
                    .resizable()
                    .frame(width: disp.width, height: disp.height)
                    .offset(offset)
            }
            .frame(width: box.width, height: box.height)
            .clipped()
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .strokeBorder(STVTheme.cardBorder, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 编辑区手势优先于弹窗 ScrollView 的滚动，避免拖图时整页跟着滚。
            .highPriorityGesture(editGesture(box: box))
            .onAppear { lastBoxSize = box }
            .onChange(of: box) { lastBoxSize = $0 }
        }
        .frame(height: 480)
    }

    /// 裁剪框在可用区域内按整屏比例取最大尺寸。
    private func boxSize(in available: CGSize) -> CGSize {
        let maxH: CGFloat = 480
        let w = min(available.width, maxH / cropAspect)
        return CGSize(width: max(w, 1), height: max(w * cropAspect, 1))
    }

    /// 图片在裁剪框里的显示尺寸：zoom=1 时刚好铺满（短边贴合）。
    private func displaySize(box: CGSize) -> CGSize {
        let img = displayImage.size
        guard img.width > 1, img.height > 1 else { return box }
        let fill = max(box.width / img.width, box.height / img.height)
        return CGSize(width: img.width * fill * zoom, height: img.height * fill * zoom)
    }

    /// 平移钳制：图片边缘不进到框内，不露空白。
    private func clamped(_ value: CGSize, box: CGSize) -> CGSize {
        let disp = displaySize(box: box)
        let maxX = max(0, (disp.width - box.width) / 2)
        let maxY = max(0, (disp.height - box.height) / 2)
        return CGSize(width: min(max(value.width, -maxX), maxX),
                      height: min(max(value.height, -maxY), maxY))
    }

    private func editGesture(box: CGSize) -> some Gesture {
        SimultaneousGesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if dragStart == nil { dragStart = offset }
                    let start = dragStart ?? .zero
                    offset = clamped(CGSize(width: start.width + value.translation.width,
                                            height: start.height + value.translation.height),
                                     box: box)
                }
                .onEnded { _ in dragStart = nil },
            MagnificationGesture()
                .onChanged { value in
                    if zoomStart == nil { zoomStart = zoom }
                    zoom = min(max((zoomStart ?? 1) * value, 1), 4)
                    offset = clamped(offset, box: box)
                }
                .onEnded { _ in zoomStart = nil }
        )
    }

    private func toolButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.stv(13, weight: .medium))
                .foregroundStyle(STVTheme.text)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(STVTheme.glass, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func rotate() {
        quarterTurns = (quarterTurns + 1) % 4
        refreshDisplayImage()
    }

    private func flip() {
        flipped.toggle()
        refreshDisplayImage()
    }

    private func reset() {
        quarterTurns = 0
        flipped = false
        zoom = 1
        offset = .zero
        refreshDisplayImage()
    }

    /// 旋转/翻转直接烘焙进编辑图，缩放/平移数学就只需处理轴对齐的图；
    /// 变换后图片尺寸变了，平移归零、缩放保留（下限仍是铺满）。
    private func refreshDisplayImage() {
        displayImage = Self.transformed(source.orientedUp(), quarterTurns: quarterTurns, flipped: flipped)
        offset = .zero
        dragStart = nil
        zoomStart = nil
    }

    private static func transformed(_ image: UIImage, quarterTurns: Int, flipped: Bool) -> UIImage {
        guard quarterTurns != 0 || flipped else { return image }
        let swap = quarterTurns % 2 != 0
        let size = swap ? CGSize(width: image.size.height, height: image.size.width) : image.size
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.rotate(by: CGFloat(quarterTurns) * .pi / 2)
            if flipped { cg.scaleBy(x: -1, y: 1) }
            image.draw(in: CGRect(x: -image.size.width / 2, y: -image.size.height / 2,
                                  width: image.size.width, height: image.size.height))
        }
    }

    /// 把当前框内区域按像素坐标裁出：显示坐标 → 像素坐标除以「每像素占的 pt」，
    /// 方向已在 displayImage 里烘焙为 .up，cgImage 像素与显示一一对应。
    private func bake() -> UIImage? {
        let box = lastBoxSize
        guard box.width > 1, box.height > 1, let cg = displayImage.cgImage else { return nil }
        let disp = displaySize(box: box)
        let pointsPerPixel = disp.width / CGFloat(cg.width)
        guard pointsPerPixel > 0 else { return nil }
        var rect = CGRect(x: ((disp.width - box.width) / 2 - offset.width) / pointsPerPixel,
                          y: ((disp.height - box.height) / 2 - offset.height) / pointsPerPixel,
                          width: box.width / pointsPerPixel,
                          height: box.height / pointsPerPixel).integral
        rect = rect.intersection(CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: CGFloat(cg.height)))
        guard rect.width >= 1, rect.height >= 1, let cropped = cg.cropping(to: rect) else { return nil }
        // 长边上限不在这里处理：回调走 store.setImage，内部统一 downscaled 到 1600。
        return UIImage(cgImage: cropped, scale: 1, orientation: .up)
    }
}

private extension Double {
    func scaled(to range: ClosedRange<Double>) -> Double {
        range.upperBound <= 1 ? self * 100 : self
    }
}

// MARK: - 清掉 UIKit 自带底色

/// `NavigationStack` 会套一层 `UINavigationController`，它自带的系统底色（深色模式下就是纯黑）
/// 会把根视图最底层的背景图整个盖掉——设置里预览正常、回到页面还是黑的，就是这层。
/// 这个探针挂在每页内容上，向上把自己和导航控制器的 view 底色刷透明。
struct ClearUIKitBackdrops: UIViewControllerRepresentable {
    var active: Bool

    func makeUIViewController(context: Context) -> ProbeVC { ProbeVC() }

    func updateUIViewController(_ vc: ProbeVC, context: Context) {
        vc.active = active
        vc.apply()
    }

    final class ProbeVC: UIViewController {
        var active = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isOpaque = false
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            apply()
        }

        func apply() {
            // `UIWindow` 自己也是黑的：只清 view controller 的话，最底那层仍然是系统黑。
            if let window = view.window {
                window.backgroundColor = active ? .clear : nil
            }
            // 从自身一路向上清到 window 的根控制器（内容和导航控制器都在链上）。
            // 注意不能跳过 `presentedViewController != nil` 的 VC：用户正是在
            // 设置 sheet 里拨开开关的，此时呈现链上的根/导航 VC 都有 presented，
            // 跳过它们等于没清——背景要等关 sheet 后切页触发 layout 才显现，
            // 正是「启用后不立即显示」的根因。被呈现的 sheet 是独立 VC，
            // 不在这条 parent 链上，清呈现者底色不会动到 sheet 本身。
            var cur: UIViewController? = self
            var depth = 0
            while let vc = cur, depth < 16 {
                if vc.isViewLoaded {
                    vc.view.backgroundColor = active ? .clear : nil
                    vc.view.isOpaque = false
                }
                cur = vc.parent
                depth += 1
            }
            // 再从 window 根控制器向下扫一遍容器层：其他 tab、已 push 的页面
            // 不在探针的 parent 链上，它们的 hosting/nav 底色不清，
            // 就会出现「部分页面背景不显示」。只清容器类 VC（导航/Tab/分屏/
            // SwiftUI hosting），不碰 presented 子树与系统容器，内容 VC 的
            // 自绘底色（如播放器纯黑）不受影响。
            if let root = view.window?.rootViewController {
                clearContainers(root, depth: 0)
            }
        }

        private func clearContainers(_ vc: UIViewController, depth: Int) {
            guard depth < 8 else { return }
            let name = String(describing: type(of: vc))
            let isContainer = vc is UINavigationController
                || vc is UITabBarController
                || vc is UISplitViewController
                || name.contains("HostingController")
            if isContainer, vc.isViewLoaded {
                vc.view.backgroundColor = active ? .clear : nil
                vc.view.isOpaque = false
            }
            for child in vc.children {
                clearContainers(child, depth: depth + 1)
            }
        }
    }
}

/// 给任意页面挂清底探针：观察背景店，开关/换图时立即重清 UIKit 容器底色，
/// 不等切页或 layout。根 tab 与路由 push 页都挂它，覆盖「部分页面不显示」。
struct ClearBackdropsWhenBackgroundActive: ViewModifier {
    @ObservedObject private var store = AppBackgroundStore.shared
    func body(content: Content) -> some View {
        // 恒清容器底色：根层地面（实底+光晕，或自定义背景图）要透过导航容器
        // 显示到每一页；store 观察保留，开关拨动时立即重清。
        let _ = store.enabled
        content.background {
            ClearUIKitBackdrops(active: true)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    func clearBackdropsWhenBackgroundActive() -> some View {
        modifier(ClearBackdropsWhenBackgroundActive())
    }
}

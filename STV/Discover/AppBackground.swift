import SwiftUI
import UIKit
import PhotosUI
import CoreImage
import ImageIO

/// 背景图与窗口宽高比不一致时的边缘填充方式。主图恒铺满整窗（裁切），
/// 填充层只作主图加载/旋转瞬间兜底，四周不再露纯色空白。
enum BackgroundFillMode: String, CaseIterable, Identifiable {
    case blur, solid, gradient
    var id: String { rawValue }
    var title: String {
        switch self {
        case .blur: return "模糊填充"
        case .solid: return "纯色"
        case .gradient: return "渐变"
        }
    }
}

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
    static let fillModeKey = "stv.bg.fillMode"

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
    /// 值本身即时生效（设置页拖动中直写本属性，经根部 environment 失效全站卡片
    /// 修饰器实时重绘）；落盘防抖 0.3s 合并，避免拖动逐帧写 UserDefaults。
    /// 旧实现松手才写 store + 每次 didSet 同步落盘，拖动中全站卡片纹丝不动。
    @Published var cardOpacity: Double {
        didSet {
            let v = min(max(cardOpacity, 0.25), 1)
            if v != cardOpacity { cardOpacity = v }
            cardOpacityPersistWork?.cancel()
            let work = DispatchWorkItem {
                UserDefaults.standard.set(v, forKey: Self.cardOpacityKey)
            }
            cardOpacityPersistWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
    private var cardOpacityPersistWork: DispatchWorkItem?

    /// 边缘填充方式（模糊填充默认 / 纯色 / 渐变），预览与实际背景同逻辑。
    @Published var fillMode: BackgroundFillMode {
        didSet { UserDefaults.standard.set(fillMode.rawValue, forKey: Self.fillModeKey) }
    }

    /// 预渲染好的「模糊 + 压暗」合成图：滚动、切页、开弹窗时不再实时模糊。
    @Published private(set) var renderedLight: UIImage?
    @Published private(set) var renderedDark: UIImage?
    /// 模糊填充用的小图（长边 ≤384、模糊 + 压暗）：GPU 拉伸铺满边缘，开销可忽略。
    @Published private(set) var renderedFillLight: UIImage?
    @Published private(set) var renderedFillDark: UIImage?
    /// 纯色/渐变填充的取色：原图平均色（未压暗，显示层按 dim 折算）。
    @Published private(set) var fillColorLight: UIColor?
    @Published private(set) var fillColorDark: UIColor?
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

    /// 模糊填充垫底图；还没渲染好时用主图兜底（拉伸后同样铺满，只是没那么糊）。
    func renderedFillImage(for scheme: ColorScheme) -> UIImage? {
        scheme == .dark ? (renderedFillDark ?? renderedFillLight ?? renderedImage(for: scheme))
                        : (renderedFillLight ?? renderedFillDark ?? renderedImage(for: scheme))
    }

    func fillColor(for scheme: ColorScheme) -> UIColor? {
        scheme == .dark ? (fillColorDark ?? fillColorLight) : (fillColorLight ?? fillColorDark)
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
        fillMode = BackgroundFillMode(rawValue: d.string(forKey: Self.fillModeKey) ?? "") ?? .blur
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
            renderedFillLight = nil
            renderedFillDark = nil
            fillColorLight = nil
            fillColorDark = nil
            if let l = Self.fileURL(.light) { try? FileManager.default.removeItem(at: l) }
            if let dk = Self.fileURL(.dark) { try? FileManager.default.removeItem(at: dk) }
            clearBackup()
        } else if let scheme {
            if let url = Self.fileURL(scheme) { try? FileManager.default.removeItem(at: url) }
            if scheme == .dark {
                darkImage = nil
                renderedDark = nil
                renderedFillDark = nil
                fillColorDark = nil
            } else {
                lightImage = nil
                renderedLight = nil
                renderedFillLight = nil
                fillColorLight = nil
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

    /// 停手 0.12s 后再重建；连续变化会被不断取消，只算最后一次。
    /// 设置页拖动中模糊/压暗只走草稿+预览实时层、不写 store，松手才提交，
    /// 所以这里的防抖只影响松手后真实背景的落定速度，0.12s 足够合并连写。
    private func scheduleRender() {
        renderWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rebuildRendered() }
        renderWork = work
        renderQueue.asyncAfter(deadline: .now() + 0.12, execute: work)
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
                    if scheme == .dark {
                        self?.renderedDark = nil; self?.renderedFillDark = nil; self?.fillColorDark = nil
                    } else {
                        self?.renderedLight = nil; self?.renderedFillLight = nil; self?.fillColorLight = nil
                    }
                }
                continue
            }
            // 浅色模式压暗弱一点，避免整屏发灰。
            let schemeDim = dm * (scheme == .dark ? 1.0 : 0.8)
            let composed = Self.compose(source, blur: b, dim: schemeDim)
            let fill = Self.composeFill(source, dim: schemeDim)
            let average = Self.averageColor(source)
            DispatchQueue.main.async { [weak self] in
                if scheme == .dark {
                    self?.renderedDark = composed; self?.renderedFillDark = fill; self?.fillColorDark = average
                } else {
                    self?.renderedLight = composed; self?.renderedFillLight = fill; self?.fillColorLight = average
                }
            }
        }
    }

    /// 设置页预览的合成结果：与实际背景层走完全相同的 compose/composeFill/
    /// averageColor + BackgroundLayerRepresentable，预览即实际（WYSIWYG）。
    /// 主图先降到长边 900 再 compose：模糊半径公式与图宽成正比，相对模糊
    /// 程度与全尺寸合成严格一致，只是合成更快。
    struct PreviewRender {
        var main: UIImage?
        var fill: UIImage?
        var color: UIColor?
    }

    static func previewRender(source: UIImage, blur: Double, dim: Double,
                              scheme: ColorScheme) -> PreviewRender {
        previewRender(thumb: previewThumb(source), color: averageColor(source),
                      blur: blur, dim: dim, scheme: scheme)
    }

    /// 预览小图（长边 900）：设置页按图片 identity 缓存一份，拖动实时层与
    /// 松手精确合成共用，不再每次合成都从原图重新降采样。
    static func previewThumb(_ source: UIImage) -> UIImage {
        downscaled(source, maxPixel: 900)
    }

    /// 预览取色（原图平均色）：只跟图片有关，设置页缓存，拖滑杆不重算。
    static func previewAverageColor(_ source: UIImage) -> UIColor? {
        averageColor(source)
    }

    static func previewRender(thumb: UIImage, color: UIColor?, blur: Double, dim: Double,
                              scheme: ColorScheme) -> PreviewRender {
        let schemeDim = dim * (scheme == .dark ? 1.0 : 0.8)
        return PreviewRender(
            main: compose(thumb, blur: blur, dim: schemeDim),
            fill: composeFill(thumb, dim: schemeDim),
            color: color)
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

    /// 模糊填充垫底图：先缩到长边 384 再模糊，显示层 GPU 拉伸铺满，
    /// 边缘是同图的拉伸模糊（不是纯色块），且不占整屏纹理。
    /// 模糊别过头：旧参数（长边 256 + blur 18，sigma 约占图宽 1/8）把颜色
    /// 结构抹到近乎平均色，横屏两侧看起来就是纯色空白；blur 12 仍柔和，
    /// 但保留同图的色块走向。预览走同一 composeFill，WYSIWYG 不变。
    private static func composeFill(_ image: UIImage, dim: Double) -> UIImage? {
        let small = downscaled(image, maxPixel: 384)
        return compose(small, blur: 12, dim: dim)
    }

    /// 原图平均色（CIAreaAverage），供纯色/渐变填充取色；失败返回 nil，显示层回落主题底色。
    private static func averageColor(_ image: UIImage) -> UIColor? {
        guard let ci = CIImage(image: image) else { return nil }
        let extent = ci.extent
        guard extent.width > 0, extent.height > 0,
              let filter = CIFilter(name: "CIAreaAverage", parameters: [
                  kCIInputImageKey: ci,
                  kCIInputExtentKey: CIVector(cgRect: extent),
              ]),
              let out = filter.outputImage else { return nil }
        var pixel: [UInt8] = [0, 0, 0, 0]
        ciContext.render(out, toBitmap: &pixel, rowBytes: 4,
                         bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                         format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                       blue: CGFloat(pixel[2]) / 255, alpha: 1)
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
/// 显示逻辑与设置页预览一致（WYSIWYG）：主图铺满整窗（resizeAspectFill 裁切），
/// 四周都应用图片；填充层（模糊/纯色/渐变）只在主图未就绪时兜底。
/// 渲染走 UIView + CALayer：旋转/分屏时只改 layer frame，contentsGravity
/// 由 GPU 做变换，不再让 SwiftUI 对整屏 Image 逐帧重排重绘。
struct AppBackgroundLayer: View {
    @ObservedObject private var store = AppBackgroundStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if store.enabled, let image = store.renderedImage(for: scheme) ?? store.resolvedImage(for: scheme) {
                BackgroundLayerRepresentable(
                    image: image,
                    fillImage: store.renderedFillImage(for: scheme),
                    mode: store.fillMode,
                    fillColor: store.fillColor(for: scheme),
                    dim: store.dim * (scheme == .dark ? 1.0 : 0.8)
                )
                // 显式吃满父级提案（外层 ignoresSafeArea 后即整窗含安全区外）：
                // 纯 UIView 的 representable 不写 frame/sizeThatFits 时尺寸靠系统
                // 推断，iPad 先竖屏后转横屏会停留在竖屏宽，背景只剩中间一条竖带。
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .animation(.easeOut(duration: 0.25), value: store.enabled)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 双层 CALayer 背景：垫底填充层（拉伸铺满）+ 主图层（完整显示）。
/// 只在图/模式/取色真正变化时才写 layer contents，布局只动 frame。
struct BackgroundLayerRepresentable: UIViewRepresentable {
    var image: UIImage
    var fillImage: UIImage?
    var mode: BackgroundFillMode
    var fillColor: UIColor?
    var dim: Double

    func makeUIView(context: Context) -> BackgroundLayerView { BackgroundLayerView() }

    func updateUIView(_ view: BackgroundLayerView, context: Context) {
        view.apply(image: image, fillImage: fillImage, mode: mode, fillColor: fillColor, dim: dim)
    }

    /// 尺寸恒等于父级提案：根层/PushedPageGround 的提案是整窗，预览的提案是
    /// 预览框，两处同逻辑（WYSIWYG）。不实现时系统按 intrinsic/systemLayoutSizeFitting
    /// 推断纯 UIView 的尺寸，旋转/分屏后可能不跟随新提案（竖屏宽的竖带 bug）。
    /// 提案无有限值时返回 nil 回落系统默认，不臆造尺寸。
    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: BackgroundLayerView,
                      context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height,
              w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    final class BackgroundLayerView: UIView {
        private let gradientLayer = CAGradientLayer()
        private let fillLayer = CALayer()
        private let mainLayer = CALayer()
        private var appliedImage: UIImage?
        private var appliedFillImage: UIImage?

        /// 无固有尺寸：宽高完全由 SwiftUI 提案决定（见 sizeThatFits），
        /// 不让 Auto Layout 推断把旋转前的旧宽高粘住。
        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isOpaque = true
            clipsToBounds = true
            setContentHuggingPriority(.defaultLow, for: .horizontal)
            setContentHuggingPriority(.defaultLow, for: .vertical)
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            // 垫底在下、主图在上；渐变层与模糊填充层二选一显隐。
            layer.addSublayer(gradientLayer)
            layer.addSublayer(fillLayer)
            layer.addSublayer(mainLayer)
            fillLayer.contentsGravity = .resizeAspectFill
            fillLayer.masksToBounds = true
            // 铺满裁切：竖图在横屏也覆盖四周，不再只剩中间一条、两侧纯色。
            mainLayer.contentsGravity = .resizeAspectFill
            mainLayer.masksToBounds = true
            gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
            gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            // 旋转/分屏只改 frame：contentsGravity 的缩放由 GPU 完成，不重绘位图。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradientLayer.frame = bounds
            fillLayer.frame = bounds
            mainLayer.frame = bounds
            CATransaction.commit()
        }

        func apply(image: UIImage, fillImage: UIImage?, mode: BackgroundFillMode,
                   fillColor: UIColor?, dim: Double) {
            // contents 只在图 identity 变化（或还没写过）时写：静态 CALayer 纹理，
            // 滚动/旋转不重传位图。显隐/底色/渐变每次同步（只是 layer 属性赋值），
            // 不用「模式+取色没变就早退」的守卫——那会让填充层停在旧显隐状态，
            // 边缘露出纯色底而非模糊填充。
            if appliedImage !== image || mainLayer.contents == nil {
                appliedImage = image
                mainLayer.contents = image.cgImage
                mainLayer.contentsScale = image.scale
            }
            let base = fillColor ?? .black
            // 三档填充都铺满 bounds（frame 在 layoutSubviews 跟随 bounds）：
            // blur=同图预渲染模糊 resizeAspectFill，solid=取色底，gradient=取色渐变层。
            backgroundColor = Self.dimmed(base, by: dim)
            switch mode {
            case .blur:
                gradientLayer.isHidden = true
                fillLayer.isHidden = false
                let fill = fillImage ?? image
                if appliedFillImage !== fill || fillLayer.contents == nil {
                    appliedFillImage = fill
                    fillLayer.contents = fill.cgImage
                    fillLayer.contentsScale = fill.scale
                }
            case .solid:
                gradientLayer.isHidden = true
                fillLayer.isHidden = true
            case .gradient:
                fillLayer.isHidden = true
                gradientLayer.isHidden = false
                gradientLayer.colors = [
                    Self.scaled(base, by: 1.25, dim: dim).cgColor,
                    Self.scaled(base, by: 0.55, dim: dim).cgColor,
                ]
            }
        }

        private static func dimmed(_ color: UIColor, by dim: Double) -> UIColor {
            scaled(color, by: 1, dim: dim)
        }

        private static func scaled(_ color: UIColor, by factor: CGFloat, dim: Double) -> UIColor {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
            let k = factor * CGFloat(1 - min(max(dim, 0), 0.8))
            return UIColor(red: min(r * k, 1), green: min(g * k, 1), blue: min(b * k, 1), alpha: 1)
        }
    }
}

/// 当前窗口真实尺寸（分屏/台前调度时 ≠ 整屏）：预览框与裁剪框的宽高比
/// 必须与实际背景层（ignoresSafeArea 铺满窗口）严格一致，不能用可能
/// 量化滞后的 layoutMetrics 桶值。
enum BackgroundWindowSize {
    static func current(fallback: LayoutMetrics) -> CGSize {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow
            ?? scenes.first?.keyWindow
        if let size = window?.bounds.size, size.width > 1, size.height > 1 { return size }
        return CGSize(width: fallback.width, height: fallback.height)
    }
}

/// 设置 - 外观与背景 里的「自定义背景」面板。
struct AppBackgroundSettingsView: View {
    @ObservedObject private var store = AppBackgroundStore.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutMetrics) private var layout
    @State private var pickerItem: PhotosPickerItem?
    @State private var busy = false
    @State private var cropItem: BackgroundCropItem?
    @State private var showSharedConfirm = false
    @State private var toast: String?
    @State private var toastIcon = "checkmark.circle.fill"
    // 滑块草稿：模糊/压暗拖动中只更新本页预览实时层（不写 store、不触发
    // 根树重排/整屏重渲染），松手全量应用；卡片透明度拖动中节流直写 store，
    // 全站卡片实时跟随。初值在 onAppear 从 store 播种。
    @State private var draftBlur: Double = 0
    @State private var draftDim: Double = 0.18
    @State private var draftCardOpacity: Double = 0.72
    @State private var editingSlider: String?
    @State private var previewRender: AppBackgroundStore.PreviewRender?
    @State private var previewRenderKey = ""
    @State private var previewRenderImageID = 0
    // 预览小图 + 取色按图片 identity 缓存：拖动实时层与松手精确合成共用，
    // 换图才重算，拖滑杆零降采样/零取色开销。
    @State private var previewThumb: UIImage?
    @State private var previewColor: UIColor?
    @State private var previewThumbImageID = 0
    // 卡片透明度拖动直写 store 的节流状态（前沿+尾随，约 30fps 上限，
    // 全站卡片经 environment 实时失效重绘；落盘防抖在 store 内）。
    @State private var lastCardCommit: Date?
    @State private var cardTrailingWork: DispatchWorkItem?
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
            // 但顺序不锁死：共用开关、滑块、填充方式在背景关闭时也能先配好，
            // 开启后立即按已配好的样子生效（预览有「未启用」角标，不误导已生效）。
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

            fillModePicker
                .disabled(!store.hasImage)
                .opacity(store.hasImage ? 1 : 0.45)

            slider("模糊", value: $draftBlur, range: 0...30) { applyDrafts() }
                .disabled(!store.hasImage)
                .opacity(store.hasImage ? 1 : 0.45)
            slider("压暗", value: $draftDim, range: 0...0.8) { applyDrafts() }
                .disabled(!store.hasImage)
                .opacity(store.hasImage ? 1 : 0.45)
            slider("卡片透明度", value: $draftCardOpacity, range: 0.25...1,
                   onDraftChange: { commitCardOpacityLive($0) }) { applyDrafts() }
                .disabled(!store.hasImage)
                .opacity(store.hasImage ? 1 : 0.45)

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
        .background(STVTheme.card(opacity: draftCardOpacity), in: RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))
        .onAppear {
            draftBlur = store.blur
            draftDim = store.dim
            draftCardOpacity = store.cardOpacity
        }
        // 外部改动（备份恢复等）同步回草稿；自己拖动中不回写，避免跳动。
        .compatOnChange(of: store.blur) { v in if editingSlider == nil { draftBlur = v } }
        .compatOnChange(of: store.dim) { v in if editingSlider == nil { draftDim = v } }
        .compatOnChange(of: store.cardOpacity) { v in if editingSlider == nil { draftCardOpacity = v } }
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

    /// 松手全量应用：三项一起写 store（落盘 + 预渲染防抖都在 store 内）。
    private func applyDrafts() {
        if store.blur != draftBlur { store.blur = draftBlur }
        if store.dim != draftDim { store.dim = draftDim }
        if store.cardOpacity != draftCardOpacity { store.cardOpacity = draftCardOpacity }
    }

    private var fillModePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("边缘填充")
                .font(.stv(14))
                .foregroundStyle(STVTheme.secondary)
            Picker("边缘填充", selection: $store.fillMode) {
                ForEach(BackgroundFillMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Text("图片铺满整屏（超出部分裁切）；边缘填充只作加载兜底，预览与实际一致。")
                .font(.stv(11))
                .foregroundStyle(STVTheme.tertiary)
        }
    }

    /// 预览真实窗口比例（WYSIWYG）：预览框宽高比 = 当前窗口宽高比，
    /// 填充方式/模糊/压暗/卡片透明度都按草稿值实时画，和实际背景同逻辑。
    /// 背景未启用时降饱和 + 「未启用」角标，不误导为已生效。
    private var preview: some View {
        GeometryReader { geo in
            let window = BackgroundWindowSize.current(fallback: layout)
            let aspect = window.width > 1 && window.height > 1 ? window.height / window.width : 2.16
            // 竖屏窗口比例很长：限高 440 并按比例收窄居中，比例本身不打折。
            let height = min(geo.size.width * aspect, 440, previewHeight)
            let width = height / aspect
            previewContent(size: CGSize(width: width, height: height))
                .frame(width: width, height: height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: previewHeight)
        .task(id: previewTaskKey) { await refreshPreviewRender() }
    }

    private var previewHeight: CGFloat {
        let window = BackgroundWindowSize.current(fallback: layout)
        let aspect = window.width > 1 && window.height > 1 ? window.height / window.width : 2.16
        // 宽度未知时按面板常见宽估算上限，GeometryReader 内再精确收窄。
        return aspect >= 1 ? 440 : min(700 * aspect, 440)
    }

    /// 正在拖模糊/压暗：预览走 GPU 实时层（小图 + SwiftUI blur + 压暗遮罩
    /// 直驱草稿值，逐帧跟手零防抖）；松手后换回精确合成图落定 WYSIWYG。
    private var previewLiveEditing: Bool {
        editingSlider == "模糊" || editingSlider == "压暗"
    }

    @ViewBuilder
    private func previewContent(size: CGSize) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .fill(STVTheme.surface(opacity: draftCardOpacity))
            if let image = store.resolvedImage(for: editScheme), store.hasImage {
                // 静止/松手：与实际背景层同一组件、同一合成管线（草稿值），
                // 模糊/压暗/三档边缘填充/取色严格一致（WYSIWYG）。
                // 换图后旧合成图作废（不拿上一张图冒充）。
                let render = previewRenderImageID == ObjectIdentifier(image).hashValue
                    ? previewRender : nil
                BackgroundLayerRepresentable(
                    image: render?.main ?? image,
                    fillImage: render?.fill,
                    mode: store.fillMode,
                    fillColor: render?.color,
                    dim: draftDim * (editDark ? 1.0 : 0.8)
                )
                // 与实际层同口径显式吃满提案（预览框），旋转后预览框变比例时跟随。
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if previewLiveEditing {
                    livePreviewLayer(image: image, size: size)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.stv(22, weight: .regular))
                        .foregroundStyle(STVTheme.tertiary)
                    Text("还没有背景图")
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
        }
        .saturation(store.enabled ? 1 : 0.35)
        .opacity(store.enabled || !store.hasImage ? 1 : 0.82)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .strokeBorder(STVTheme.cardBorder, lineWidth: 0.7))
        .overlay(alignment: .topLeading) {
            if store.hasImage, let source = store.fallbackSource(for: editScheme) {
                Text("来自\(source == .dark ? "深色" : "浅色")模式 · 兜底显示")
                    .font(.stv(11, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Space.sm)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .padding(8)
            }
        }
        .overlay(alignment: .topTrailing) {
            if store.hasImage && !store.enabled {
                Text("未启用 · 仅预览")
                    .font(.stv(11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Space.sm)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if store.hasImage {
                // 卡片样本压在预览图上跟随草稿：拖动中只动这里，不动全站卡片。
                VStack(alignment: .leading, spacing: 2) {
                    Text("卡片预览")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(STVTheme.text)
                    Text("透明度 \(Int((draftCardOpacity * 100).rounded()))%")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.secondary)
                }
                .padding(.horizontal, DS.Space.md)
                .padding(.vertical, 8)
                // 样本恒按草稿不透明度画（背景未启用也如实预览，见 cardPreview）。
                .background(STVTheme.cardPreview(opacity: draftCardOpacity),
                            in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .strokeBorder(STVTheme.cardBorder, lineWidth: 0.7))
                .padding(8)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let image = store.resolvedImage(for: editScheme), store.hasImage {
                Label("调整裁剪", systemImage: "crop")
                    .font(.stv(11, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Space.sm)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .padding(8)
                    .contentShape(Capsule())
                    .onTapGesture {
                        DS.tick()
                        cropItem = BackgroundCropItem(image: image)
                    }
            }
        }
    }

    /// 拖动实时层：缓存小图（未就绪时原图，GPU 缩放）+ SwiftUI blur +
    /// 黑色压暗遮罩，全部直驱草稿值，逐帧跟手、无防抖、无 CI 合成。
    /// 半径换算与 compose 同口径：compose 在 900px 小图上半径 =
    /// blur × 900/400 px，折到预览框宽 W pt 即 blur × W/400 pt，
    /// 相对模糊程度与松手后的精确合成一致，落定时无可见跳变；
    /// 压暗遮罩与 compose 的黑 alpha 合成数学等价。
    /// SwiftUI blur 边缘会透出下层：按半径微放大盖住边缘，下层精确合成图
    /// 垫底兜底（填充层/取色不变），不露空白。
    @ViewBuilder
    private func livePreviewLayer(image: UIImage, size: CGSize) -> some View {
        let thumb = previewThumbImageID == ObjectIdentifier(image).hashValue
            ? (previewThumb ?? image) : image
        let blurRadius = draftBlur * max(size.width, 1) / 400
        let edgeScale = 1 + min(0.3, blurRadius * 2.5 / max(min(size.width, size.height), 1))
        ZStack {
            Image(uiImage: thumb)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .scaleEffect(edgeScale)
                .blur(radius: blurRadius)
            Color.black.opacity(draftDim * (editDark ? 1.0 : 0.8))
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .allowsHitTesting(false)
    }

    /// 精确合成的触发键：含编辑状态，松手（editing 变 nil）必触发一次落定合成。
    private var previewTaskKey: String {
        let imageID = store.resolvedImage(for: editScheme).map { ObjectIdentifier($0).hashValue } ?? 0
        return "\(imageID)|\(editDark)|\(Int((draftBlur * 100).rounded()))|\(Int((draftDim * 1000).rounded()))|\(editingSlider ?? "-")"
    }

    private func refreshPreviewRender() async {
        let key = previewTaskKey
        guard let source = store.resolvedImage(for: editScheme), store.hasImage else { return }
        let imageID = ObjectIdentifier(source).hashValue
        // 小图 + 取色缓存：换图才重算（后台），拖滑杆不重复降采样/取色。
        if previewThumbImageID != imageID {
            let cached = await Task.detached(priority: .userInitiated) {
                (AppBackgroundStore.previewThumb(source),
                 AppBackgroundStore.previewAverageColor(source))
            }.value
            guard !Task.isCancelled else { return }
            // 期间换了图：不把旧图缓存写进来，等新图自己的 task。
            guard store.resolvedImage(for: editScheme).map({ ObjectIdentifier($0).hashValue }) == imageID
            else { return }
            previewThumb = cached.0
            previewColor = cached.1
            previewThumbImageID = imageID
        }
        // 拖模糊/压暗中：实时层已逐帧反馈，不做 CI 合成（旧实现停手 70ms
        // 才换图、拖动中预览冻结，正是延迟感来源）；松手后 key 变化再落定。
        guard !previewLiveEditing, key != previewRenderKey else { return }
        let blur = draftBlur, dim = draftDim, scheme = editScheme
        let thumb = previewThumb ?? source
        let color = previewColor
        let render = await Task.detached(priority: .userInitiated) {
            AppBackgroundStore.previewRender(thumb: thumb, color: color,
                                             blur: blur, dim: dim, scheme: scheme)
        }.value
        guard !Task.isCancelled, key == previewTaskKey else { return }
        previewRender = render
        previewRenderKey = key
        previewRenderImageID = imageID
    }

    /// 卡片透明度拖动直写 store（前沿+尾随节流 ~33ms）：根部 environment
    /// 随之失效全站卡片修饰器，拖动即实时生效，不再松手才变。
    /// 落盘防抖在 store 的 didSet 内，这里只管值。
    private func commitCardOpacityLive(_ v: Double) {
        let now = Date()
        if lastCardCommit.map({ now.timeIntervalSince($0) >= 0.033 }) ?? true {
            cardTrailingWork?.cancel(); cardTrailingWork = nil
            lastCardCommit = now
            if store.cardOpacity != v { store.cardOpacity = v }
        } else if let lastCardCommit {
            cardTrailingWork?.cancel()
            let storeRef = store
            let work = DispatchWorkItem {
                if storeRef.cardOpacity != v { storeRef.cardOpacity = v }
            }
            cardTrailingWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + max(0, 0.033 - now.timeIntervalSince(lastCardCommit)),
                execute: work)
        }
    }

    /// 草稿滑块：拖动中改草稿（预览实时层/样本逐帧跟随），松手 `onCommit`
    /// 全量应用；`onDraftChange` 供卡片透明度拖动中直写 store 全站实时。
    /// 辅助功能/键盘步进没有拖动过程，值变即应用。
    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        onDraftChange: ((Double) -> Void)? = nil,
                        onCommit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.stv(14)).foregroundStyle(STVTheme.secondary)
                Spacer()
                Text(String(format: "%.0f", value.wrappedValue.scaled(to: range)))
                    .font(.stv(12)).monospacedDigit()
                    .foregroundStyle(STVTheme.tertiary)
            }
            Slider(value: value, in: range, onEditingChanged: { editing in
                editingSlider = editing ? title : nil
                if !editing {
                    cardTrailingWork?.cancel(); cardTrailingWork = nil
                    lastCardCommit = nil
                    onCommit()
                }
            })
            .tint(STVTheme.accent)
            .compatOnChange(of: value.wrappedValue) { v in
                if editingSlider == title { onDraftChange?(v) }
                if editingSlider == nil { onCommit() }
            }
        }
    }
}

// MARK: - 背景裁剪编辑

/// 裁剪弹窗的入参快照：打开时定格当前模式的原图，编辑期间 store 变化不影响它。
private struct BackgroundCropItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// 在现有背景图基础上调整裁剪：框的宽高比 = 当前窗口宽高比（背景实际显示比例），
/// 双指缩放（下限刚好铺满框、上限 4 倍）、拖动平移（不露空白边），
/// 另有旋转 90° / 水平翻转 / 重置。确认时把变换烘焙进像素后回调，
/// 编辑的是原图本身，模糊/压暗不烘焙（仍由预渲染 compose 处理）。
/// 注意是破坏性裁剪：再次编辑基于已裁剪的图，框外内容不再保留。
struct BackgroundCropEditor: View {
    let source: UIImage
    var onConfirm: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutMetrics) private var layout
    @State private var showBakeError = false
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

    /// 裁剪框高/宽 = 当前窗口高/宽（分屏/台前调度时窗口≠整屏，按整屏裁会和实际显示对不上）。
    /// layoutMetrics 来自根视图的窗口视口；未播种时才回落整屏。
    private var cropAspect: CGFloat {
        let window = BackgroundWindowSize.current(fallback: layout)
        guard window.width > 1, window.height > 1 else { return 2 }
        return window.height / window.width
    }

    var body: some View {
        AppModalContainer(
            title: "调整裁剪",
            cancelTitle: "取消",
            confirmTitle: "完成",
            onCancel: { dismiss() },
            onConfirm: {
                // 裁剪失败不静默关闭：留在编辑器里说明，用户可重置后重试。
                if let cropped = bake() {
                    onConfirm(cropped)
                    dismiss()
                } else {
                    showBakeError = true
                }
            }
        ) {
            VStack(spacing: 14) {
                cropArea
                HStack(spacing: 10) {
                    toolButton("旋转", icon: "rotate.right") { rotate() }
                    toolButton("翻转", icon: "arrow.left.and.right") { flip() }
                    toolButton("重置", icon: "arrow.counterclockwise") { reset() }
                }
                Text("双指缩放、拖动平移，框内就是当前窗口背景的显示范围")
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.tertiary)
            }
            .padding(16)
        }
        .alert("裁剪失败", isPresented: $showBakeError) {
            Button("重置后重试") { reset() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前裁剪范围无法生成图片，已保留编辑状态。可以重置缩放与位置后重试。")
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
            .onAppear {
                lastBoxSize = box
                offset = clamped(offset, box: box)
            }
            .compatOnChange(of: box) { newBox in
                // 旋转/窗口尺寸变化后框变了：缩放钳回 1...4、平移按新框重钳，不露黑边。
                lastBoxSize = newBox
                zoom = min(max(zoom, 1), 4)
                dragStart = nil
                zoomStart = nil
                offset = clamped(offset, box: newBox)
            }
        }
        .frame(height: cropAreaHeight)
    }

    /// 编辑区高度随窗口走：横屏窗口矮，固定 480 会把工具行顶出可视区。
    private var cropAreaHeight: CGFloat {
        let windowH = layout.height > 1 ? layout.height : UIScreen.main.bounds.height
        return min(520, max(260, windowH * 0.55))
    }

    /// 裁剪框在可用区域内按窗口比例取最大尺寸。
    private func boxSize(in available: CGSize) -> CGSize {
        let w = min(available.width, available.height / cropAspect)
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
///
/// 探针只挂在每个根 tab 上（路由 push 页不再各挂一个）：一次扫描整棵容器树，
/// 含其他 tab 与已 push 页的 hosting/nav 容器。
/// 触发时机只有生命周期与背景开关：didMove / viewWillAppear / viewDidAppear /
/// viewWillDisappear（push 时根页消失，借此在转场后重扫新 push 的容器）/
/// updateUIViewController 里 active 真正变化时。**绝不在 viewDidLayoutSubviews 里跑**——
/// 旧实现每次 layout（旋转逐帧）全树扫描，是横竖屏卡顿的主因之一。
/// 已是目标底色的 view 跳过写入，避免无谓的 layer 属性变更与重绘。
struct ClearUIKitBackdrops: UIViewControllerRepresentable {
    var active: Bool

    func makeUIViewController(context: Context) -> ProbeVC {
        let vc = ProbeVC()
        vc.active = active
        return vc
    }

    func updateUIViewController(_ vc: ProbeVC, context: Context) {
        // 背景开关拨动才重扫；普通 SwiftUI 更新（滚动、旋转重排）不触发全树扫描。
        guard vc.active != active else { return }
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
            if parent != nil { apply() }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            // push 新页时根页消失：等转场落定后重扫，把新 push 页的容器底色清掉。
            // 只排一次延后扫描，不跟随 layout/动画逐帧跑。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.apply()
            }
        }

        func apply() {
            guard isViewLoaded, view.window != nil else { return }
            // `UIWindow` 自己也是黑的：只清 view controller 的话，最底那层仍然是系统黑。
            if let window = view.window {
                Self.setBackdrop(window, active: active)
            }
            // 从自身一路向上清到 window 的根控制器（内容和导航控制器都在链上）。
            // 注意不能跳过 `presentedViewController != nil` 的 VC：用户正是在
            // 设置 sheet 里拨开开关的，此时呈现链上的根/导航 VC 都有 presented，
            // 跳过它们等于没清——背景要等关 sheet 后切页才显现。
            // 被呈现的 sheet 是独立 VC，不在这条 parent 链上，
            // 清呈现者底色不会动到 sheet 本身。
            var cur: UIViewController? = self
            var depth = 0
            while let vc = cur, depth < 16 {
                if vc.isViewLoaded { Self.setBackdrop(vc.view, active: active) }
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

        /// 已是目标状态就跳过写入：重复赋值 backgroundColor/isOpaque 会让 layer
        /// 标脏重绘，旋转时整树逐个写一遍正是卡顿来源。
        private static func setBackdrop(_ view: UIView, active: Bool) {
            let target: UIColor? = active ? .clear : nil
            let current = view.backgroundColor
            let same = (current == nil && target == nil)
                || (current != nil && target != nil && current!.isEqual(target!))
            if !same { view.backgroundColor = target }
            if view.isOpaque { view.isOpaque = false }
        }

        private func clearContainers(_ vc: UIViewController, depth: Int) {
            guard depth < 8 else { return }
            let name = String(describing: type(of: vc))
            let isContainer = vc is UINavigationController
                || vc is UITabBarController
                || vc is UISplitViewController
                || name.contains("HostingController")
            if isContainer, vc.isViewLoaded {
                Self.setBackdrop(vc.view, active: active)
            }
            for child in vc.children {
                clearContainers(child, depth: depth + 1)
            }
        }
    }
}

/// 给根 tab 内容挂清底探针。路由 push 页不挂（根探针一次扫全树）。
/// 不观察背景店：恒清底色与开关无关，观察只会让滑块拖动时整页跟着重排。
struct ClearBackdropsWhenBackgroundActive: ViewModifier {
    func body(content: Content) -> some View {
        // 恒清容器底色：根层地面（实底+光晕，或自定义背景图）要透过导航容器
        // 显示到每一页；开关拨动无需重清，容器底色本来就是透明的。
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

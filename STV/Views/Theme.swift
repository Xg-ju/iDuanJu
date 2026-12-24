import SwiftUI
import UIKit

// MARK: - App Visual Theme & Appearance Store

/// User-selectable control/bar surface material for iOS (preserves the full Obsidian/Paper + Doodle visual identity in both modes):
/// - `doodle`: Signature Obsidian / Warm Paper frosted controls with hand-drawn sketch rims.
/// - `liquidGlass`: Native iOS 26+ transparent Liquid Glass (`.glassEffect`) on floating docks, pills, nav buttons & sheets, keeping all Doodle icons, titles, sparkles & Acid Lime/Olive palette intact.
/// - `doodleGold`: 手绘金——深色暖黑底 + 鎏金高亮 + 金色手绘虚线描边（浅色为暖奶油底），
///   星星/波浪线等手绘图案随高亮变金。外观页「主题」在默认与手绘金之间二选一，
///   不再单独暴露曜石手绘/液态玻璃（默认档内部仍按平台走那两套材质）。
enum AppVisualTheme: String, CaseIterable, Identifiable, Hashable {
    case doodle = "doodle"
    case liquidGlass = "liquid_glass"
    case doodleGold = "doodle_gold"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .doodle: return "曜石手绘"
        case .liquidGlass: return "液态玻璃"
        case .doodleGold: return "手绘金"
        }
    }

    var subtitle: String {
        switch self {
        case .doodle: return "磨砂手账 · 虚线描边"
        case .doodleGold: return "深色金 · 手绘描边"
        case .liquidGlass:
            if #available(iOS 26.0, *) {
                return "原生大液态玻璃 · 自动收缩底栏"
            }
            return "高透毛玻璃拟态 · 保留涂鸦"
        }
    }

    static var platformDefault: AppVisualTheme {
        if #available(iOS 26.0, *) { return .liquidGlass }
        return .doodle
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable, Hashable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
final class AppThemeStore: ObservableObject {
    static let shared = AppThemeStore()
    static let visualKey = "stv.theme.visual"
    static let appearanceKey = "stv.theme.appearance"
    /// 切到手绘金之前的默认档材质（曜石手绘/液态玻璃）与高亮色，切回「默认」时原样恢复，
    /// 不让用户先前选的薄荷绿/樱花粉等被主题包吞掉。
    private static let visualBeforeGoldKey = "stv.theme.visualBeforeGold"
    private static let accentBeforeGoldKey = "stv.theme.accentBeforeGold"
    private static let accentHexBeforeGoldKey = "stv.theme.accentHexBeforeGold"

    nonisolated(unsafe) static var currentVisualTheme: AppVisualTheme = AppVisualTheme.platformDefault

    @Published var visualTheme: AppVisualTheme {
        didSet {
            Self.currentVisualTheme = visualTheme
            UserDefaults.standard.set(visualTheme.rawValue, forKey: Self.visualKey)
        }
    }

    @Published var appearance: AppAppearanceMode {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
            if appearance != .system { AchievementCenter.shared.note("decor.appearance") }
            StatusBarGate.shared.refreshAppearance(animated: false, reason: "appearanceChanged")
        }
    }

    // MARK: 页面显示开关（首页/我的页继续观看各自独立 / 观看历史 / 我的收藏）
    static let showContinueKey = "stv.home.showContinue"
    static let showProfileContinueKey = "stv.profile.showContinue"
    static let showHistoryKey = "stv.home.showHistory"
    static let showFavoritesKey = "stv.home.showFavorites"

    @Published var showHomeContinue: Bool {
        didSet { UserDefaults.standard.set(showHomeContinue, forKey: Self.showContinueKey) }
    }
    @Published var showProfileContinue: Bool {
        didSet { UserDefaults.standard.set(showProfileContinue, forKey: Self.showProfileContinueKey) }
    }
    @Published var showHomeHistory: Bool {
        didSet { UserDefaults.standard.set(showHomeHistory, forKey: Self.showHistoryKey) }
    }
    @Published var showHomeFavorites: Bool {
        didSet { UserDefaults.standard.set(showHomeFavorites, forKey: Self.showFavoritesKey) }
    }

    private init() {
        let d = UserDefaults.standard
        let savedVisual = d.string(forKey: Self.visualKey).flatMap(AppVisualTheme.init(rawValue:)) ?? AppVisualTheme.platformDefault
        let savedAppearance = d.string(forKey: Self.appearanceKey).flatMap(AppAppearanceMode.init(rawValue:)) ?? .system
        self.visualTheme = savedVisual
        self.appearance = savedAppearance
        let savedShowContinue = d.object(forKey: Self.showContinueKey) as? Bool ?? true
        self.showHomeContinue = savedShowContinue
        // 旧版首页与我的页共用一个开关：新开关未存过时继承旧值，升级后显示不变，之后各自独立。
        self.showProfileContinue = d.object(forKey: Self.showProfileContinueKey) as? Bool ?? savedShowContinue
        // 继承值立即落盘冻结：否则只改首页开关、重启后我的页又会跟着变，等于没拆开。
        if d.object(forKey: Self.showProfileContinueKey) == nil {
            d.set(savedShowContinue, forKey: Self.showProfileContinueKey)
        }
        self.showHomeHistory = d.object(forKey: Self.showHistoryKey) as? Bool ?? true
        self.showHomeFavorites = d.object(forKey: Self.showFavoritesKey) as? Bool ?? true
        Self.currentVisualTheme = savedVisual
    }

    /// 外观页「主题」二选一：默认 ⇄ 手绘金。
    /// 手绘金是主题包：材质切金色手绘描边、高亮切鎏金预设；切回默认时恢复
    /// 进入手绘金之前的材质与高亮（用户在手绘金期间自己改过高亮则不覆盖他的新选择）。
    func setDoodleGold(_ on: Bool) {
        let d = UserDefaults.standard
        let accent = AppAccentStore.shared
        if on {
            guard visualTheme != .doodleGold else { return }
            d.set(visualTheme.rawValue, forKey: Self.visualBeforeGoldKey)
            if accent.selectedID != "gold" {
                d.set(accent.selectedID, forKey: Self.accentBeforeGoldKey)
                if let hex = accent.customHex {
                    d.set(hex, forKey: Self.accentHexBeforeGoldKey)
                } else {
                    d.removeObject(forKey: Self.accentHexBeforeGoldKey)
                }
            }
            visualTheme = .doodleGold
            accent.select("gold")
        } else {
            guard visualTheme == .doodleGold else { return }
            let saved = d.string(forKey: Self.visualBeforeGoldKey)
                .flatMap(AppVisualTheme.init(rawValue:))
            visualTheme = (saved == .doodleGold ? nil : saved) ?? AppVisualTheme.platformDefault
            if accent.selectedID == "gold",
               let previous = d.string(forKey: Self.accentBeforeGoldKey) {
                if previous == "custom", let hex = d.string(forKey: Self.accentHexBeforeGoldKey) {
                    accent.selectCustom(hex)
                } else {
                    accent.select(previous)
                }
            }
        }
    }

    func reloadFromDefaults() {
        let d = UserDefaults.standard
        let v = d.string(forKey: Self.visualKey).flatMap(AppVisualTheme.init(rawValue:)) ?? AppVisualTheme.platformDefault
        let a = d.string(forKey: Self.appearanceKey).flatMap(AppAppearanceMode.init(rawValue:)) ?? .system
        if visualTheme != v { visualTheme = v }
        if appearance != a { appearance = a }
        let showContinue = d.object(forKey: Self.showContinueKey) as? Bool ?? true
        if showHomeContinue != showContinue { showHomeContinue = showContinue }
        let showProfileContinue = d.object(forKey: Self.showProfileContinueKey) as? Bool ?? self.showProfileContinue
        if self.showProfileContinue != showProfileContinue { self.showProfileContinue = showProfileContinue }
        let showHistory = d.object(forKey: Self.showHistoryKey) as? Bool ?? true
        if showHomeHistory != showHistory { showHomeHistory = showHistory }
        let showFavorites = d.object(forKey: Self.showFavoritesKey) as? Bool ?? true
        if showHomeFavorites != showFavorites { showHomeFavorites = showFavorites }
    }
}

private struct AppVisualThemeKey: EnvironmentKey { static let defaultValue: AppVisualTheme = AppVisualTheme.platformDefault }
extension EnvironmentValues {
    var appVisualTheme: AppVisualTheme {
        get { self[AppVisualThemeKey.self] }
        set { self[AppVisualThemeKey.self] = newValue }
    }
}

/// 卡片不透明度（自定义背景滑杆）的环境注入。
/// `STVTheme.card` 是静态计算属性、直接读单例：视图 body 不重算就永远读不到新值，
/// 而 SwiftUI 会跳过输入未变的子视图 body——根视图观察 store 并不保证卡片修饰器重算，
/// 这正是滑杆拖动后各页卡片纹丝不动的根因。把数值放进 environment 后，
/// 读它的卡片修饰器（DSCardGround / YMCardModifier 等）会被精确失效重绘，
/// 且只在透明度变化时失效，不跟模糊/压暗拖动陪跑。注入点：STVApp 根 + AppModalContainer。
private struct STVCardOpacityKey: EnvironmentKey { static let defaultValue: Double = 0.88 }
extension EnvironmentValues {
    var stvCardOpacity: Double {
        get { self[STVCardOpacityKey.self] }
        set { self[STVCardOpacityKey.self] = newValue }
    }
}

/// Unified app palette (Obsidian / Warm Paper + Acid Lime / Olive + Heart Pink), shared across both
/// Obsidian Doodle and Liquid Glass surface modes so switching glass never strips the Doodle brand identity.
/// Screens that must stay dark (player, image viewer, manga reader) scope `.stvLocalColorScheme(.dark)` to their
/// own subtree + leaf hosting controller, so underlying NavigationStack pages stay in the user's light/dark theme.
enum STVTheme {
    static var isLiquidGlass: Bool { AppThemeStore.currentVisualTheme == .liquidGlass }
    /// 手绘金：暖黑/暖奶油底 + 金色描边与高亮。静态 token 按当前主题取值，
    /// 根视图观察 AppThemeStore，切换时整棵树重绘（与强调色同一条刷新路径）。
    static var isDoodleGold: Bool { AppThemeStore.currentVisualTheme == .doodleGold }

    static var bgBase: Color {
        isDoodleGold
            ? adaptive(light: (0.973, 0.949, 0.906), dark: (0.043, 0.035, 0.024))
            : adaptive(light: (0.965, 0.961, 0.945), dark: (0.039, 0.039, 0.047))
    }
    /// 开了自定义背景时整页让出底色，背景图从最底层透上来。
    /// 有自定义背景图时页面底色必须透明，否则会把根视图最底层那张图盖死。
    /// 静态标记只做快速判断，再兜一层 Store 的真实状态，避免晚一拍导致整页还是黑的。
    /// 背景是否真的在生效：直接读 store 的真实状态，不依赖那个可能「晚一拍」的静态标记，
    /// 否则换字体/换主题触发整树重绘的瞬间会读到旧值，页面又画回不透明底色把图盖死。
    static var backgroundActive: Bool {
        let store = AppBackgroundStore.shared
        return store.enabled && store.hasImage
    }
    /// 背景生效时的页面底：不能用 `.clear`——全透明色不参与 hitTest，
    /// 页面空白处（卡片间隙、内容下方）的触摸会穿透 ScrollView 落到窗口，
    /// 表现为「手指放在空白处滑不动页面」。0.1% 黑肉眼不可见，但整页可命中，
    /// 滚动手势在空白处也能起手。
    static let bgClearButHittable = Color.black.opacity(0.001)
    /// 页面底恒近透明：实底 + AmbientGlow 一层在 RootTabView 全局根层，
    /// 自定义背景开启时根层换背景图、光晕让位。各页只透出根层，不再自绘底色/光晕。
    static var bg: Color { bgClearButHittable }
    /// 永远实底：前景字色/渐变收尾/标签底/遮罩/WebView 底等非页面底语义用它。
    /// 背景开启时 bg 近透明，拿它当字色或遮罩会无字/露出下层（语义过载）。
    static var bgSolid: Color { bgBase }
    /// 页面里的常态面（列表行、弹出面）。启用自定义背景时改半透明，避免整片纯白把图盖死。
    /// 卡片不透明度统一档位（用户在自定义背景里调）；surface/elevated 由它派生，不再各写各的 alpha。
    static var cardOpacity: Double { AppBackgroundStore.shared.cardOpacity }
    /// 参数化版本：调用方从 `@Environment(\.stvCardOpacity)` 读值传入，
    /// environment 变化才会失效重绘；无参版本只适合本身已观察背景店的视图。
    static func surface(opacity: Double) -> Color {
        guard backgroundActive else {
            return isDoodleGold
                ? adaptive(light: (1, 0.988, 0.961), dark: (0.090, 0.075, 0.051))
                : adaptive(light: (1, 1, 1), dark: (0.078, 0.078, 0.094))
        }
        let a = max(opacity - 0.08, 0.15)
        return rgba(light: (255, 255, 255, a), dark: (14, 14, 16, a))
    }
    static var surface: Color { surface(opacity: cardOpacity) }
    /// 次级面（卡片内的分区底）。同上：有背景时浅/深给出一致的透出比例。
    static func elevated(opacity: Double) -> Color {
        guard backgroundActive else {
            return isDoodleGold
                ? adaptive(light: (0.937, 0.906, 0.843), dark: (0.133, 0.110, 0.071))
                : adaptive(light: (0.922, 0.918, 0.902), dark: (0.149, 0.153, 0.176))
        }
        let a = max(opacity - 0.16, 0.12)
        return rgba(light: (255, 255, 255, a), dark: (24, 24, 28, a))
    }
    static var elevated: Color { elevated(opacity: cardOpacity) }
    private static let textBase = adaptive(light: (0.078, 0.078, 0.086), dark: (0.957, 0.957, 0.965))
    private static let secondaryBase = adaptive(light: (0.392, 0.400, 0.431), dark: (0.604, 0.612, 0.651))
    /// 自定义字体颜色（浅/深各一份）按当前模式取色；某模式没设就用该模式的主题默认色，
    /// 次/三级在自定义色上按不透明度分层。两套都没设返回 nil，完全走主题默认。
    private static func customText(opacity: Double,
                                   lightBase: (Double, Double, Double, Double),
                                   darkBase: (Double, Double, Double, Double)) -> Color? {
        let light = AppTextStore.fontColorLight
        let dark = AppTextStore.fontColorDark
        guard light != nil || dark != nil else { return nil }
        return Color(UIColor { t in
            if t.userInterfaceStyle == .dark {
                if let dark { return dark.withAlphaComponent(opacity) }
                return UIColor(red: darkBase.0 / 255, green: darkBase.1 / 255, blue: darkBase.2 / 255, alpha: darkBase.3)
            }
            if let light { return light.withAlphaComponent(opacity) }
            return UIColor(red: lightBase.0 / 255, green: lightBase.1 / 255, blue: lightBase.2 / 255, alpha: lightBase.3)
        })
    }
    /// 主文字色：当前模式设了自定义字体颜色就用它，否则主题默认。
    static var text: Color {
        customText(opacity: 1,
                   lightBase: (20, 20, 22, 1), darkBase: (244, 244, 246, 1)) ?? textBase
    }
    /// 次级文字：自定义字体颜色的 72% 不透明度，保持层级。
    static var secondary: Color {
        customText(opacity: 0.72,
                   lightBase: (100, 102, 110, 1), darkBase: (154, 156, 166, 1)) ?? secondaryBase
    }
    /// 主题自带高亮色回落（手绘金为鎏金，其余为晴空青——收敛批3新默认；
    /// 荧光绿已降为普通预设，见 AppAccentStore.presets）。
    /// 正常路径强调色恒有选中预设/自定义值，这里只作兜底。
    static var accentBase: Color {
        isDoodleGold
            ? adaptive(light: (0.620, 0.420, 0.000), dark: (0.961, 0.761, 0.282))
            : adaptive(light: (0.024, 0.545, 0.643), dark: (0.353, 0.867, 0.949))
    }
    /// 全局强调色：用户在外观与主题里选过色就走选中的颜色，否则用 `accentBase`。
    static var accent: Color {
        guard let pair = AppAccentStore.activePair else { return accentBase }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? pair.dark : pair.light })
    }
    static let accentWarm = adaptive(light: (0.835, 0.522, 0.078), dark: (0.949, 0.710, 0.361))

    // MARK: Unified editorial tokens (shared with Yimeng Music palette — crisp obsidian/cream + acid lime/olive)
    /// Third-level text: dimension labels, hints, timestamps.
    private static let tertiaryBase = rgba(light: (100, 102, 110, 0.68), dark: (154, 156, 166, 0.64))
    /// 三级文字：自定义字体颜色的 50% 不透明度。
    static var tertiary: Color {
        customText(opacity: 0.5,
                   lightBase: (100, 102, 110, 0.68), darkBase: (154, 156, 166, 0.64)) ?? tertiaryBase
    }
    /// Unselected control ground (chips, segmented track, round buttons).
    /// 自定义背景开启时跟随卡片不透明度滑杆派生（收敛批3）：chip/胶囊底
    /// 走 surface 派生档（比卡片低一档），不再直填恒定 ~0.06 alpha——
    /// 此前滑杆调不动 chip 底、背景图上 chip 几乎透明看不清。
    static func glass(opacity: Double) -> Color {
        guard backgroundActive else {
            return isDoodleGold
                ? rgba(light: (120, 84, 10, 0.07), dark: (255, 214, 140, 0.08))
                : rgba(light: (20, 20, 22, 0.055), dark: (255, 255, 255, 0.07))
        }
        let a = max(opacity - 0.25, 0.35)
        return rgba(light: (255, 255, 255, a), dark: (14, 14, 16, a))
    }
    static var glass: Color { glass(opacity: cardOpacity) }
    static var glassBorder: Color {
        isDoodleGold
            ? rgba(light: (158, 107, 0, 0.38), dark: (245, 194, 72, 0.42))
            : rgba(light: (20, 20, 22, 0.11), dark: (255, 255, 255, 0.13))
    }
    /// 1 px separators between rows / around the segmented track.
    static var hairline: Color {
        isDoodleGold
            ? rgba(light: (120, 84, 10, 0.16), dark: (245, 194, 72, 0.18))
            : rgba(light: (20, 20, 22, 0.09), dark: (255, 255, 255, 0.10))
    }
    /// 强调色的低饱和底色（选中行、图标底座、标签底）。
    static var accentSoft: Color { accent.opacity(0.13) }
    /// 强调色的描边。
    static var accentLine: Color { accent.opacity(0.40) }
    /// Text / icon on a solid accent fill：按强调色亮度自动选黑 / 白。
    static var onAccent: Color {
        guard let on = AppAccentStore.activeOnColor else {
            return rgba(light: (255, 255, 255, 1), dark: (10, 10, 12, 1))
        }
        return Color(on)
    }
    static let warmSoft = rgba(light: (213, 133, 20, 0.12), dark: (242, 181, 92, 0.15))
    static let ok = rgba(light: (30, 158, 87, 1), dark: (95, 208, 138, 1))
    static let okSoft = rgba(light: (30, 158, 87, 0.12), dark: (95, 208, 138, 0.14))
    /// Cards: crisp obsidian translucency in dark, warm white + subtle rim in light.
    /// 卡片底色：没有自定义背景时保持原主题（浅色纯白、深色微透白）；
    /// 启用背景后两套模式统一改成半透明，浅色不会再糊一层不透明白。
    static func card(opacity: Double) -> Color {
        guard backgroundActive else {
            return isDoodleGold
                ? rgba(light: (255, 252, 245, 1), dark: (255, 214, 140, 0.065))
                : rgba(light: (255, 255, 255, 1), dark: (255, 255, 255, 0.055))
        }
        return rgba(light: (255, 255, 255, opacity), dark: (12, 12, 14, opacity))
    }
    static var card: Color { card(opacity: cardOpacity) }
    /// 设置页卡片样本专用：无视背景是否启用、恒按给定不透明度画。
    /// `card(opacity:)` 在背景未启用时忽略参数返回实底，样本若走它，
    /// 背景关着拖透明度滑杆样本纹丝不动，看起来像滑杆坏了；样本的职责
    /// 就是预览「启用后」的样子，必须如实跟随草稿。
    static func cardPreview(opacity: Double) -> Color {
        rgba(light: (255, 255, 255, opacity), dark: (12, 12, 14, opacity))
    }
    /// 卡片描边：手绘金下是金色（配合 DSCardGround 的虚线 = 手绘描边）。
    static var cardBorder: Color {
        isDoodleGold
            ? rgba(light: (158, 107, 0, 0.42), dark: (245, 194, 72, 0.45))
            : rgba(light: (20, 20, 22, 0.09), dark: (255, 255, 255, 0.11))
    }
    /// Selected thumb of the segmented control and neutral ("全部") chips.
    /// 背景开启时同走 surface 派生档，跟随滑杆（与 glass 同口径）。
    static func thumb(opacity: Double) -> Color {
        if backgroundActive { return surface(opacity: opacity) }
        return isDoodleGold
            ? rgba(light: (255, 252, 245, 1), dark: (255, 214, 140, 0.20))
            : rgba(light: (255, 255, 255, 1), dark: (255, 255, 255, 0.16))
    }
    static var thumb: Color { thumb(opacity: cardOpacity) }
    /// Floating bars (tab bar, sticky filter, play bar) under the blur.
    static var bar: Color {
        isDoodleGold
            ? rgba(light: (250, 242, 231, 0.86), dark: (24, 19, 12, 0.82))
            : rgba(light: (246, 245, 241, 0.84), dark: (16, 16, 20, 0.78))
    }
    static var sheet: Color {
        isDoodleGold
            ? rgba(light: (250, 242, 231, 1), dark: (26, 21, 13, 1))
            : rgba(light: (246, 245, 241, 1), dark: (20, 20, 24, 1))
    }
    static var rail: Color {
        isDoodleGold
            ? rgba(light: (120, 84, 10, 0.05), dark: (255, 214, 140, 0.05))
            : rgba(light: (20, 20, 22, 0.035), dark: (255, 255, 255, 0.04))
    }
    static let gold = rgba(light: (219, 154, 0, 1), dark: (255, 199, 64, 1))
    static let silver = rgba(light: (135, 147, 173, 1), dark: (199, 209, 230, 1))
    static let bronze = rgba(light: (197, 115, 58, 1), dark: (219, 140, 82, 1))
    /// Pinned headers: page colour at 82 % under the blur.
    static var pin: Color {
        isDoodleGold
            ? rgba(light: (250, 242, 231, 0.86), dark: (14, 11, 7, 0.85))
            : rgba(light: (246, 245, 241, 0.84), dark: (10, 10, 12, 0.82))
    }
    static let dim = rgba(light: (20, 20, 22, 0.34), dark: (0, 0, 0, 0.56))
    /// Card / thumb shadows only exist in light mode (dark relies on borders).
    static let shadowSoft = rgba(light: (20, 20, 22, 0.06), dark: (0, 0, 0, 0))
    static let shadowThumb = rgba(light: (20, 20, 22, 0.10), dark: (0, 0, 0, 0))
    static let barShadow = rgba(light: (20, 20, 22, 0.12), dark: (0, 0, 0, 0.34))
    /// Top-of-page ambient glow：跟随当前强调色派生（旧实现写死荧光绿，
    /// 用户换高亮色后页顶仍泛绿光，与新色混排）。
    static var ambientWarm: [Color] { [accent.opacity(0.13), accent.opacity(0.05)] }
    static var ambientCool: [Color] { [accent.opacity(0.11), accent.opacity(0.04)] }
    /// Yimeng heart pink for favorites and destructive badges.
    static let favorite = rgba(light: (230, 57, 132, 1), dark: (255, 95, 168, 1))
    static let favoriteSoft = rgba(light: (230, 57, 132, 0.11), dark: (255, 95, 168, 0.17))
    static let favoriteLine = rgba(light: (230, 57, 132, 0.32), dark: (255, 95, 168, 0.42))
    static func rankColor(_ r: Int) -> Color { r == 1 ? gold : r == 2 ? silver : r == 3 ? bronze : tertiary }

    // MARK: 语义色 Token（新代码只引用这一层，命名按用途而不是颜色）
    /// 页面底色 / 分区底色 / 卡片 / 更高一层的浮起面。
    static var bgPrimary: Color { bg }
    static var bgSecondary: Color { surface }
    static var bgCard: Color { card }
    static var bgElevated: Color { elevated }
    /// 三级文字：主文案 / 说明 / 次要提示。
    static var textPrimary: Color { text }
    static var textSecondary: Color { secondary }
    static var textTertiary: Color { tertiary }
    /// 高亮色与其上的前景色（预设 / 自定义强调色都从这里取值）。
    static var accentPrimary: Color { accent }
    static var accentOnPrimary: Color { onAccent }
    /// 高亮的低饱和背景与描边。
    static var accentSoftBackground: Color { accentSoft }
    static var accentBorder: Color { accentLine }
    /// 细描边 / 分割线。
    static var borderSubtle: Color { cardBorder }
    static var divider: Color { hairline }
    /// 自定义背景的压暗遮罩（叠在图片上）。
    static var overlayDim: Color { dim }
    /// 状态色。
    static let danger = rgba(light: (214, 58, 58, 1), dark: (255, 107, 107, 1))
    static let dangerSoft = rgba(light: (214, 58, 58, 0.11), dark: (255, 107, 107, 0.16))
    /// 徽章稀有度里的铂金 / 钻石。
    static let platinum = rgba(light: (126, 140, 165, 1), dark: (188, 202, 226, 1))
    static let diamond = rgba(light: (54, 148, 178, 1), dark: (120, 226, 240, 1))
    static var warning: Color { accentWarm }
    static var success: Color { ok }
    /// 玻璃面：侧栏 / 底栏 / 弹窗的填充与描边。
    static var glassBackground: Color { glass }
    static var glassBorderLine: Color { glassBorder }

    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(UIColor { t in
            let c = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
    private static func rgba(light: (Double, Double, Double, Double), dark: (Double, Double, Double, Double)) -> Color {
        Color(UIColor { t in
            let c = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: c.3)
        })
    }
}

struct GlassBackground: ViewModifier {
    var radius: CGFloat = DS.Radius.lg
    func body(content: Content) -> some View {
        content.liquidGlass(corner: radius)
    }
}

extension View {
    func stvGlass(_ radius: CGFloat = DS.Radius.lg) -> some View { modifier(GlassBackground(radius: radius)) }

    /// Scopes `scheme` strictly to this screen's SwiftUI subtree and its own leaf `UIViewController` (never
    /// `UINavigationController`, `UITabBarController`, or `UIWindow`), preventing pushed dark pages from turning
    /// underlying light-mode pages black during back-swipe / pop transitions.
    func stvLocalColorScheme(_ scheme: ColorScheme) -> some View {
        self.environment(\.colorScheme, scheme)
            .background(LocalInterfaceStyleHost(style: scheme == .dark ? .dark : .light))
    }

    /// Locks a presented sheet's SwiftUI environment AND UIKit sheet/presentation controller style to `scheme`,
    /// preventing reader paper overrides or full-height (`.large`) detent transitions from turning sheet text black in dark mode.
    func stvSheetColorScheme(_ scheme: ColorScheme) -> some View {
        self.environment(\.colorScheme, scheme)
            .background(SheetInterfaceStyleHost(style: scheme == .dark ? .dark : .light))
    }
}

private struct SheetInterfaceStyleHost: UIViewRepresentable {
    let style: UIUserInterfaceStyle
    func makeUIView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.targetStyle = style
        v.isUserInteractionEnabled = false
        v.isHidden = true
        return v
    }
    func updateUIView(_ uiView: ProbeView, context: Context) {
        if uiView.targetStyle != style {
            uiView.targetStyle = style
            uiView.applyStyle()
        }
    }

    final class ProbeView: UIView {
        var targetStyle: UIUserInterfaceStyle = .dark
        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyStyle()
        }
        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            applyStyle()
        }
        func applyStyle() {
            var responder: UIResponder? = self
            while let cur = responder {
                if let vc = cur as? UIViewController {
                    if vc.overrideUserInterfaceStyle != targetStyle {
                        vc.overrideUserInterfaceStyle = targetStyle
                    }
                    if let container = vc.presentationController?.containerView, container.overrideUserInterfaceStyle != targetStyle {
                        container.overrideUserInterfaceStyle = targetStyle
                    }
                    if vc.presentingViewController != nil { break }
                }
                responder = cur.next
            }
        }
    }
}

private struct LocalInterfaceStyleHost: UIViewRepresentable {
    let style: UIUserInterfaceStyle
    func makeUIView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.targetStyle = style
        v.isUserInteractionEnabled = false
        v.isHidden = true
        return v
    }
    func updateUIView(_ uiView: ProbeView, context: Context) {
        if uiView.targetStyle != style {
            uiView.targetStyle = style
            uiView.applyStyle()
        }
    }

    final class ProbeView: UIView {
        var targetStyle: UIUserInterfaceStyle = .dark
        private weak var appliedVC: UIViewController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyStyle()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            applyStyle()
        }

        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            applyStyle()
        }

        func applyStyle() {
            guard let window else { return }
            let root = window.rootViewController
            var responder: UIResponder? = self
            var leafVC: UIViewController?
            while let cur = responder {
                if let vc = cur as? UIViewController {
                    if vc is UINavigationController || vc is UITabBarController || vc is UISplitViewController || vc === root {
                        break
                    }
                    leafVC = vc
                }
                responder = cur.next
            }
            guard let vc = leafVC else { return }
            appliedVC = vc
            if vc.overrideUserInterfaceStyle != targetStyle {
                vc.overrideUserInterfaceStyle = targetStyle
            }
        }
    }
}

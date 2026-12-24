import SwiftUI
import UIKit

enum SizeTier: Equatable, Hashable {
    case compact, medium, expanded
}

/// Unified responsive layout metrics shared across iPhone, iPad, Split View, and Stage Manager.
/// Breakpoints match Android `LayoutMetrics` (Compact < 600, Medium 600..<840, Expanded >= 840).
struct LayoutMetrics: Equatable {
    var width: CGFloat = 390
    var height: CGFloat = 844
    /// iPad 侧边导航展开态（根视图由 @AppStorage 注入，持久化跨启动保留）：
    /// 展开图标+文字、收起只图标。只影响 railWidth，不影响 tier/列数。
    var sideNavExpanded: Bool = true
    /// 侧边栏完全隐藏：栏宽归零、内容占满，只留左边缘唤出手柄。
    var sideNavHidden: Bool = false
    /// 展开态栏宽：由根视图按当前导航标题（含改名、「片库」、「收起」）量字宽后注入，
    /// 见 `measuredSideNavExpandedWidth(titles:)`；默认取下限（默认两字标题的钳制结果）。
    /// 收起 / 隐藏不读它，恒为 72 / 0。
    var sideNavExpandedWidth: CGFloat = LayoutMetrics.sideNavExpandedMinWidth

    /// 贴左全高侧边栏收起档总宽（即内容区 leading inset，栏体恰好占满、不留空）。
    static let sideNavCollapsedWidth: CGFloat = 72
    /// 展开态动态宽钳制区间：下限保住默认两字标题的呼吸感（公式值约 137，钳到 148），
    /// 上限防 12 字改名 / 大字号把 600pt 分屏窗的内容区挤没（超限标题尾部截断）。
    static let sideNavExpandedMinWidth: CGFloat = 148
    static let sideNavExpandedMaxWidth: CGFloat = 268

    // 展开态行几何（与 RootTabView 的 NavBarItem / 切换行共用同一份常量，防公式与排版漂移）：
    // 栏宽 = 外边距×2 + 行内边距×2 + 图标槽 + 图标字距 + 最长标题字宽 + 尾部余量。
    // （侧栏行无手绘星星槽：手绘预算不进侧栏未选中行。）
    static let sideNavOuterHorizontalPadding: CGFloat = DS.Space.md
    static let sideNavRowHorizontalPadding: CGFloat = 12
    static let sideNavIconSlotWidth: CGFloat = 26
    static let sideNavIconTextSpacing: CGFloat = 12
    static let sideNavTrailingSlack: CGFloat = 8
    /// 侧栏标题字号（NavBarItem 的 `.stv(15)`）；量宽与渲染必须同口径，改一处同步另一处。
    static let sideNavTitleFontSize: CGFloat = 15
    /// 除标题字宽外的全部横向占用：24 + 24 + 26 + 12 + 8 = 94。
    static var sideNavExpandedChromeWidth: CGFloat {
        sideNavOuterHorizontalPadding * 2 + sideNavRowHorizontalPadding * 2
            + sideNavIconSlotWidth + sideNavIconTextSpacing
            + sideNavTrailingSlack
    }

    /// 把最长标题字宽换算成展开栏宽并钳制到 [148, 268]（纯函数，便于单测）。
    static func clampedSideNavExpandedWidth(maxTitleWidth: CGFloat) -> CGFloat {
        min(max(sideNavExpandedChromeWidth + max(0, maxTitleWidth), sideNavExpandedMinWidth),
            sideNavExpandedMaxWidth)
    }

    /// 量单个标题在侧栏实际渲染字体下的宽度：与 `Font.stv(15, weight: .bold)` 同口径
    /// （全局字号倍率 + 自定义字体族），且恒按选中态粗体量——任一项都可能被选中，
    /// 按粗体量宽可避免切换选中时栏宽跳动。
    static func sideNavTitleWidth(_ title: String) -> CGFloat {
        let size = AppTextStore.scaled(sideNavTitleFontSize)
        let font: UIFont
        if let family = AppFontStore.activeFamily {
            let descriptor = UIFontDescriptor(fontAttributes: [
                .family: family,
                .traits: [UIFontDescriptor.TraitKey.weight: NSNumber(value: Double(UIFont.Weight.bold.rawValue))],
            ])
            font = UIFont(descriptor: descriptor, size: size)
        } else {
            font = .systemFont(ofSize: size, weight: .bold)
        }
        return ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }

    /// 展开栏宽 = 钳制(94 + 最长标题字宽)。标题集应含全部可见导航项 +「片库」+「收起」；
    /// 改名 / 显隐 / 字号 / 字体变化后根视图重算并注入，栏宽与内容 inset 自动适配。
    static func measuredSideNavExpandedWidth(titles: [String]) -> CGFloat {
        clampedSideNavExpandedWidth(maxTitleWidth: titles.map(sideNavTitleWidth).max() ?? 0)
    }

    /// 注入值再钳制一次：任何调用方传偏了，栏宽与 inset 也不越界。
    var effectiveSideNavExpandedWidth: CGFloat {
        min(max(sideNavExpandedWidth, Self.sideNavExpandedMinWidth), Self.sideNavExpandedMaxWidth)
    }

    var tier: SizeTier {
        if width >= 840 { return .expanded }
        if width >= 600 { return .medium }
        return .compact
    }

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    /// Tablet-class canvas: iPad, or an unfolded foldable display (e.g. iPhone Duo inner screen 669×951 / 951×669)
    /// whose shorter side is >= 600 pt. Folded Duo outer screen (466×678) and standard iPhones stay `false`.
    var isTabletCanvas: Bool { isPad || min(width, height) >= 600 }
    var isLandscape: Bool { width > height }

    /// Resolves the responsive layout viewport size without letting the software keyboard shrink `height`
    /// below compact breakpoints (such as `< 740` pt on standard iPhones).
    static func resolveViewportSize(stable: CGSize, fallback: CGSize) -> CGSize {
        guard stable.width > 1, stable.height > 1 else { return fallback }
        if abs(stable.width - fallback.width) <= 1 {
            return stable
        }
        return fallback
    }
    /// 量化签名：只有它变化时根视图才立即更新 metrics 环境。
    /// 含 tier/列数/rail/横竖等离散布局档位，以及各页直接读 width/height 时用到的
    /// 阈值档（600/700/740/760/840/1180、height<740）和 40pt 粗粒度桶——
    /// 分屏/台前调度拖拽时逐帧尺寸变化不再逐帧重排整棵树，停手后由根视图防抖补齐精确值。
    struct QuantizedSignature: Hashable {
        var tier: SizeTier
        var posterCols: Int
        var wideCardCols: Int
        var episodeCols: Int
        var continueGridCols: Int
        var useRail: Bool
        var sideNavExpanded: Bool
        var sideNavHidden: Bool
        /// 展开态动态栏宽本身：改名 / 字号变化使它变化时签名随之变化，
        /// 即使当前收起（inset 仍 72）也立即刷新 metrics，展开时不滞留旧宽。
        var sideNavExpandedWidth: CGFloat
        /// 内容区 leading inset 本身（展开为动态宽 / 收起 72 / 隐藏 0 / 非侧栏 0）：
        /// 签名含它，收起/隐藏/改名切换必触发 metrics 立即更新，内容不滞留在旧 inset 下与栏重叠。
        var railLeadingInset: CGFloat
        var isLandscape: Bool
        var isTabletCanvas: Bool
        var widthBucket: Int
        var heightBucket: Int
        var widthThresholds: Int
        var shortHeight: Bool
    }

    var quantizedSignature: QuantizedSignature {
        var thresholds = 0
        for (i, t) in [600, 700, 740, 760, 840, 1180].enumerated() where width >= CGFloat(t) {
            thresholds |= 1 << i
        }
        return QuantizedSignature(
            tier: tier,
            posterCols: posterCols,
            wideCardCols: wideCardCols,
            episodeCols: episodeCols,
            continueGridCols: continueGridCols,
            useRail: useRail,
            sideNavExpanded: sideNavExpanded,
            sideNavHidden: sideNavHidden,
            sideNavExpandedWidth: effectiveSideNavExpandedWidth,
            railLeadingInset: railLeadingInset,
            isLandscape: isLandscape,
            isTabletCanvas: isTabletCanvas,
            widthBucket: Int(width / 40),
            heightBucket: Int(height / 40),
            widthThresholds: thresholds,
            shortHeight: height < 740
        )
    }

    var isUltra: Bool { width >= 1180 }
    /// 侧边导航：平板画布（iPad / 折叠屏内屏）宽 >= 600 即走侧边（含 iPad 竖屏，
    /// 不再落到底部/顶部胶囊）；非平板保持原 >= 840 宽屏轨，iPhone 常规宽度底部导航不变。
    /// iPad 分屏窄窗（< 600）回落底部胶囊，避免侧边挤占内容。
    var useRail: Bool { width >= 840 || (isTabletCanvas && width >= 600) }
    var railWidth: CGFloat { sideNavHidden ? 0 : (sideNavExpanded ? effectiveSideNavExpandedWidth : Self.sideNavCollapsedWidth) }
    /// 内容区 leading inset：侧边栏模式扣栏宽（展开/收起/隐藏三档），底部导航模式为 0。
    /// 凡是拿窗口宽算内容宽/居中位置的地方都扣这个，不要只扣 railWidth——
    /// 非侧边栏时 railWidth 仍是展开宽，会把 iPhone 内容算窄。
    var railLeadingInset: CGFloat { useRail ? railWidth : 0 }
    var useTwoPageReader: Bool { width >= 840 && isLandscape }

    /// 统一页面边距（「我的」页实际值）：左右 `DS.Space.page` 16、
    /// 上 `pageTop` 8、下 `pageBottom` 24；旧 16/24/28 按 tier 分档已废除，
    /// 平板与手机、根页与二级页一律这组 token。
    var pagePadding: CGFloat { DS.Space.page }
    var pageTopPadding: CGFloat { DS.Space.pageTop }
    var pageBottomPadding: CGFloat { DS.Space.pageBottom }

    /// 网格可用内容宽：窗口宽扣侧边导航（展开/收起都算）与左右页边距。
    /// 旧列数只按窗口宽分档、不扣侧边栏，海报随侧边栏展开/窗口变化被拉大或
    /// 缩小且各页不一致；现在列数按 DS.Poster 目标宽反推，海报恒为标准档宽。
    var contentWidth: CGFloat {
        max(0, width - (useRail ? railWidth : 0) - pagePadding * 2)
    }

    /// 列数取最接近目标卡宽的整数（四舍五入而非向下取整，避免临界宽度
    /// 卡宽跳变过大）；minCols 保底窄窗/分屏不挤成一列。
    private func gridCols(target: CGFloat, spacing: CGFloat, minCols: Int) -> Int {
        max(minCols, Int(((contentWidth + spacing) / (target + spacing)).rounded()))
    }

    /// 竖版网格列数走 DS.Poster.gridColumns（直播网格档，全站唯一公式）。

    /// Portrait poster grid columns (home, category, manga, TVBox, library, novel, search).
    /// 目标卡宽 = DS.Poster.standard，网格海报与货架海报同宽。
    var posterCols: Int { DS.Poster.gridColumns(containerWidth: contentWidth, spacing: DS.Space.s10) }

    /// Continue watching grid columns on tablets (0 = horizontal phone shelf).
    /// 平板继续观看是横版封面网格，列数与横版网格一致（旧 2/4 列把 16:9 卡拉到 220+ 宽）。
    var continueGridCols: Int { tier == .compact ? 0 : wideCardCols }

    /// Horizontal shelf poster card width: 全端 DS.Poster.standard，
    /// 与竖版网格同档同宽。
    var shelfCardWidth: CGFloat { DS.Poster.standard.width }

    /// Horizontal shelf wide (16:9) card width: 全端 DS.Poster.Wide.standard。
    var wideShelfCardWidth: CGFloat { DS.Poster.Wide.standard.width }

    /// Landscape / wide card grid columns. 目标卡宽 240（收敛批4：横版网格
    /// 按 240 反推，不再按货架宽 176 把 iPad 卡拉大/挤小）。
    var wideCardCols: Int { gridCols(target: DS.Poster.Wide.gridTargetWidth, spacing: DS.Space.s10, minCols: 2) }

    /// 按目标卡宽反推列数（全站唯一公式）：竖 132 / 横 240 / 列表行等
    /// 各传自己的目标宽，删各页写死 2/3 列与宽度阈值分档。
    static func columns(containerWidth: CGFloat, target: CGFloat,
                        spacing: CGFloat = 10, minCols: Int = 1, maxCols: Int = 12) -> Int {
        let raw = Int(((max(0, containerWidth) + spacing) / (target + spacing)).rounded())
        return min(maxCols, max(minCols, raw))
    }

    /// 选集列数按容器宽反推：数字集目标格宽 52、命名集 118，
    /// 上限 12/6 防宽屏变一墙小格，下限保窄窗可点。
    static func episodeColumns(containerWidth: CGFloat, named: Bool) -> Int {
        columns(containerWidth: containerWidth, target: named ? 118 : 52,
                spacing: 8, minCols: named ? 2 : 4, maxCols: named ? 6 : 12)
    }

    /// Episode selector grid columns inside detail and player sheets.
    var episodeCols: Int {
        if width >= 1180 { return 12 }
        if width >= 840 { return 10 }
        if width >= 600 { return 8 }
        return 6
    }

    var detailMaxWidth: CGFloat? {
        switch tier {
        case .compact: return nil
        case .medium: return 780
        case .expanded: return 1240
        }
    }
    var readerMaxWidth: CGFloat? {
        switch tier {
        case .compact: return nil
        case .medium: return 560
        case .expanded: return 640
        }
    }
    var mangaMaxWidth: CGFloat? { tier == .compact ? nil : 760 }

    func posterGridItems(spacing: CGFloat = 10, alignment: Alignment = .top) -> [GridItem] {
        let cols = DS.Poster.gridColumns(containerWidth: contentWidth, spacing: spacing)
        return Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: alignment), count: cols)
    }

    func wideGridItems(spacing: CGFloat = 12, alignment: Alignment = .top) -> [GridItem] {
        let cols = gridCols(target: DS.Poster.Wide.gridTargetWidth, spacing: spacing, minCols: 2)
        return Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: alignment), count: cols)
    }

    func episodeGridItems(spacing: CGFloat = 8) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: spacing), count: episodeCols)
    }

    /// Episode columns for a concrete container (drawer / popover), not the whole
    /// window: an iPad landscape window is 1180pt+ (12 cols) but the drawer that
    /// hosts the grid is only 340pt, which used to squeeze cells to ~16-20pt.
    /// Cells stay >= ~48pt wide and the count is clamped so wide sheets don't
    /// turn into a wall of tiny numbers.
    static func episodeGridItems(containerWidth: CGFloat, spacing: CGFloat = 8) -> [GridItem] {
        let usable = max(0, containerWidth)
        let cols = max(4, min(8, Int((usable + spacing) / (48 + spacing))))
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: cols)
    }
}

private struct LayoutMetricsKey: EnvironmentKey {
    static let defaultValue = LayoutMetrics()
}

private struct RailLeadingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct SideNavigationTabIDsKey: EnvironmentKey {
    static let defaultValue: Set<Int> = []
}

extension EnvironmentValues {
    var layoutMetrics: LayoutMetrics {
        get { self[LayoutMetricsKey.self] }
        set { self[LayoutMetricsKey.self] = newValue }
    }
    /// Horizontal offset reserved for the full-height side navigation bar; pages size content beside it.
    /// 根 tab 页由 Stack 注入栏宽；push 进二级页后侧边栏隐藏，路由层重置为 0。
    var railLeadingInset: CGFloat {
        get { self[RailLeadingInsetKey.self] }
        set { self[RailLeadingInsetKey.self] = newValue }
    }
    /// 侧边栏模式下左侧导航正在显示的 tab id 集合（含侧栏专属「片库」）；
    /// 底部导航模式为空集。页面大标题按自身 tab id 判断隐藏，不看标题文案，
    /// 用户给底栏改名后判断不失效。
    var sideNavigationTabIDs: Set<Int> {
        get { self[SideNavigationTabIDsKey.self] }
        set { self[SideNavigationTabIDsKey.self] = newValue }
    }
}

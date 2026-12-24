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

    /// 贴左全高侧边栏两档总宽（即内容区 leading inset，栏体恰好占满、不留空）：展开 / 收起。
    static let sideNavExpandedWidth: CGFloat = 212
    static let sideNavCollapsedWidth: CGFloat = 72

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
    var railWidth: CGFloat { sideNavHidden ? 0 : (sideNavExpanded ? Self.sideNavExpandedWidth : Self.sideNavCollapsedWidth) }
    /// 内容区 leading inset：侧边栏模式扣栏宽（展开/收起/隐藏三档），底部导航模式为 0。
    /// 凡是拿窗口宽算内容宽/居中位置的地方都扣这个，不要只扣 railWidth——
    /// 非侧边栏时 railWidth 仍是展开宽，会把 iPhone 内容算窄。
    var railLeadingInset: CGFloat { useRail ? railWidth : 0 }
    var useTwoPageReader: Bool { width >= 840 && isLandscape }

    /// Horizontal page gutter: 16 phone, 24 tablet portrait/split, 28 tablet landscape.
    var pagePadding: CGFloat {
        switch tier {
        case .expanded: return 28
        case .medium: return 24
        case .compact: return 16
        }
    }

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

    /// Portrait poster grid columns (home, category, manga, TVBox, library, novel, search).
    /// 目标卡宽 = DS.Poster.standard，网格海报与货架海报同宽。
    var posterCols: Int { gridCols(target: DS.Poster.standard.width, spacing: 10, minCols: 3) }

    /// Continue watching grid columns on tablets (0 = horizontal phone shelf).
    /// 平板继续观看是横版封面网格，列数与横版网格一致（旧 2/4 列把 16:9 卡拉到 220+ 宽）。
    var continueGridCols: Int { tier == .compact ? 0 : wideCardCols }

    /// Horizontal shelf poster card width: 全端 DS.Poster.standard，
    /// 与网格同宽（旧平板 132/146 比网格还大一圈）。
    var shelfCardWidth: CGFloat { DS.Poster.standard.width }

    /// Horizontal shelf wide (16:9) card width: 全端 DS.Poster.Wide.standard。
    var wideShelfCardWidth: CGFloat { DS.Poster.Wide.standard.width }

    /// Landscape / wide card grid columns. 目标卡宽 = DS.Poster.Wide.standard。
    var wideCardCols: Int { gridCols(target: DS.Poster.Wide.standard.width, spacing: 10, minCols: 2) }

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
        let cols = gridCols(target: DS.Poster.standard.width, spacing: spacing, minCols: 3)
        return Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: alignment), count: cols)
    }

    func wideGridItems(spacing: CGFloat = 12, alignment: Alignment = .top) -> [GridItem] {
        let cols = gridCols(target: DS.Poster.Wide.standard.width, spacing: spacing, minCols: 2)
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

private struct SideNavigationTitlesKey: EnvironmentKey {
    static let defaultValue: Set<String> = []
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
    /// 侧边栏模式下左侧导航正在显示的标题集合（含「搜索」，含用户改名后的实际文案）；
    /// 底部导航模式为空集。页面大标题与其中同名时隐藏，避免与左侧导航重复；
    /// 不同名（如音乐页子频道「推荐」）不在集合内，照常显示。
    var sideNavigationTitles: Set<String> {
        get { self[SideNavigationTitlesKey.self] }
        set { self[SideNavigationTitlesKey.self] = newValue }
    }
}

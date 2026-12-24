import SwiftUI

// 悬浮顶栏（抖音式）：顶栏文字 / 胶囊常驻悬浮在内容之上，底只有一层
// 透明→渐变遮罩（无实底条、无分割线），内容从其下穿过滚动。
//
// 与 `liquidTopBar`（GlassKit）的区别：那个会随滚动折叠滑走（与底部 Dock
// 联动，是首页/搜索/音乐紧凑栏的既有行为）；本组件不折叠、不滑走，
// 给原本「VStack 实底顶栏」或「标题在滚动区里」的页面用：
// 发现（非抖音平台）/ 找剧 / 小说 / 我的 / 音乐宽屏 / 各模式页频道条。
//
// 结构：`safeAreaInset` 留出与顶栏等高的透明占位（首屏内容不被挡），
// 顶栏本体走 `overlay` 悬浮；滚动时内容进入占位区、从渐变遮罩下穿过。
// 占位高度由顶栏实测（PreferenceKey），`estimatedHeight` 只作首帧播种，
// 避免首帧内容先钻到顶栏底下再跳下来。iOS 16 可用（safeAreaInset /
// overlay / PreferenceKey 均为 iOS 15+）。
//
// 注意与并行分支 feat/nav-polish 的 DSTopBar 可能冲突：本组件独立成文件、
// 不改 GlassKit / DesignKit 的既有顶栏，合并时二选一或让 DSTopBar 内部
// 改走 `floatingTopBar` 即可，调用点不变。

/// 顶栏渐变遮罩：顶部最浓（保状态栏与顶栏文字可读）、到顶栏下缘渐弱、
/// 再用 `fade` pt 完全溶解。自定义背景开启时降低浓度让背景图透出；
/// 「降低透明度」开启时接近实底。作 `background` 用时自动向上出血到
/// 状态栏（ignoresSafeArea .top），向下出血 `fade` pt。
struct FloatingTopBarScrim: View {
    /// 顶栏占位高（调用方实测值），遮罩尺寸只认它、不量几何。
    var height: CGFloat
    var fade: CGFloat = DS.Metric.headerFade
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// 向上出血盖状态栏的固定量。旧写法 GeometryReader + ignoresSafeArea(.top)
    /// 量高：开屏/切页时安全区还没定型（状态栏、侧栏、Dock 收缩逐帧变），
    /// 遮罩高与渐变停点跟着反复重算、被祖先动画带着一动一动地飘。
    /// 改固定出血 + 显式高度后，安全区怎么变遮罩都不动。
    private static let topBleed: CGFloat = 120

    private var topOpacity: Double {
        if reduceTransparency { return 0.97 }
        return STVTheme.backgroundActive ? 0.62 : 0.88
    }

    var body: some View {
        let bleed = Self.topBleed
        let total = bleed + height + fade
        let top = topOpacity
        LinearGradient(
            stops: [
                .init(color: STVTheme.bgSolid.opacity(top), location: 0),
                .init(color: STVTheme.bgSolid.opacity(top * 0.72),
                      location: (bleed + height * 0.55) / total),
                .init(color: STVTheme.bgSolid.opacity(top * 0.38),
                      location: (bleed + height) / total),
                .init(color: STVTheme.bgSolid.opacity(0), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(maxWidth: .infinity)
        .frame(height: total)
        // 本体只占顶栏高：上溢出血盖状态栏，下溢 fade 是溶解带。
        .offset(y: -bleed)
        .frame(height: height, alignment: .top)
        // 占位高首帧校正（估算→实测）不许被切页/开屏的祖先动画带着滑动。
        .transaction { $0.disablesAnimations = true }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct FloatingTopBarHeightKey: PreferenceKey {
    // Optional：区分「还没测到」与「顶栏为空（侧边栏模式标题隐藏）测得 0」，
    // 后者占位必须塌缩到 0，只留状态栏渐变带。
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

private struct FloatingTopBarModifier<Bar: View>: ViewModifier {
    let estimatedHeight: CGFloat
    var enabled = true
    var onHeightChange: ((CGFloat) -> Void)?
    let bar: Bar
    @State private var height: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            floating(content)
        } else {
            content
        }
    }

    private func floating(_ content: Content) -> some View {
        let reserved = height ?? estimatedHeight
        return content
            // 首屏让位：透明占位与顶栏等高，内容静止时不被挡；
            // 滚动后内容进入占位区，从悬浮顶栏下穿过。
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear
                    .frame(height: reserved)
                    .accessibilityHidden(true)
            }
            // 占位高只做首帧校正，恒瞬时落定：被祖先动画（切 tab/侧栏收展）
            // 带着变高会让整页内容连同遮罩一起上下飘、抖。
            .animation(nil, value: reserved)
            // iOS 26 系统 scroll-edge 模糊带会与渐变遮罩叠成奶白条，关掉。
            .hideScrollEdgeEffect()
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    // 遮罩单独一层铺满宽且不吃手势：顶栏空白处仍可起手滚动，
                    // 只有文字/胶囊本体（bar 的实际 bounds）接收点击。
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: reserved)
                        .background { FloatingTopBarScrim(height: reserved) }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    bar
                        .background {
                            GeometryReader { g in
                                Color.clear.preference(
                                    key: FloatingTopBarHeightKey.self,
                                    value: g.size.height
                                )
                            }
                        }
                }
            }
            .onPreferenceChange(FloatingTopBarHeightKey.self) { measured in
                // 量化到整 pt + 1pt 死区：亚像素量测噪声反复回写会让占位/遮罩
                // 一帧帧微动（开屏时最明显）；校正本身禁用动画瞬时落定。
                guard let measured else { return }
                let quantized = measured.rounded()
                guard abs(quantized - (height ?? -1)) > 1 else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    height = quantized
                    onHeightChange?(quantized)
                }
            }
    }
}

extension View {
    /// 抖音式悬浮顶栏：`bar` 常驻悬浮、渐变遮罩底、内容从其下穿过滚动，
    /// 首屏由等高透明 inset 让位不被挡。`estimatedHeight` 为首帧占位播种
    /// （实测后自动校正）；`onHeightChange` 供页面把其它悬浮件（如找剧
    /// 筛选 sticky 条）定位到顶栏下缘。
    func floatingTopBar<Bar: View>(
        estimatedHeight: CGFloat = 56,
        enabled: Bool = true,
        onHeightChange: ((CGFloat) -> Void)? = nil,
        @ViewBuilder _ bar: () -> Bar
    ) -> some View {
        modifier(FloatingTopBarModifier(
            estimatedHeight: estimatedHeight,
            enabled: enabled,
            onHeightChange: onHeightChange,
            bar: bar()
        ))
    }
}

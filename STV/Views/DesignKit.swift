import SwiftUI
import UIKit

// i短剧 redesign building blocks (ui-redesign/styles.css + video.css). Colours come from STVTheme; every size here
// is the spec's pt value. Screens compose these instead of styling controls ad hoc.
// Floating controls (bars, round buttons, capsules) are Liquid Glass through GlassKit; cards, rows and chips inside
// scrolling content stay plain. Form controls and overlays live in DSControls.swift / DSOverlays.swift.

enum DS {
    /// Shared control metrics (tab/chip unification): one height per control class, app-wide.
    enum Metric {
        /// Level-3 filter chip (ToneChip / AdaptiveChip).
        static let chipHeight: CGFloat = 32
        /// Dense chip (detail episode grids, folder member strip).
        static let chipSmallHeight: CGFloat = 28
        /// Menu capsule (platform switcher, channel button, DSPicker.menu) and Level-2 segmented track.
        static let menuHeight: CGFloat = 40
        static let segmentedHeight: CGFloat = 40
        /// Level-1 underline channel tabs.
        static let tabHeight: CGFloat = 40
        static let tabSmallHeight: CGFloat = 34
        /// Header backdrop dissolve band below the bar (see LiquidEdgeFade).
        static let headerFade: CGFloat = 28
        /// Sub-page navigation bar row.
        static let navBarHeight: CGFloat = 44
        /// Round icon button visual size (hit area is `touchTarget`).
        static let iconButtonSize: CGFloat = 40
        static let touchTarget: CGFloat = 44
        /// Primary pill button / its small variant.
        static let pillButtonHeight: CGFloat = 48
        static let pillButtonSmallHeight: CGFloat = 32
        /// Toast bottom offsets: page default / inside a sheet / above the mini player.
        static let toastBottom: CGFloat = 24
        static let toastSheetBottom: CGFloat = 12
        static let toastMiniPlayerBottom: CGFloat = 78
    }

    /// Spacing ladder. 页面边距以「我的」页（ProfileView）实际值为准定版：
    /// 左右 16（大标题 / 账号卡 / 设置卡 / 横滑首卡左缘）、上 8、下 24
    /// （ProfileView 外层 `.padding(.top, 8).padding(.bottom, 24)`）。
    /// `page`/`pageLeading`/`pageTrailing` 是左右边距，`pageTop`/`pageBottom`
    /// 是上下边距——四边不同值，不许再假设四边同值；手机/平板/分屏、根页/
    /// 二级页一律这组 token（或 `dsPagePadding()`），不许再写 20/24/28/32
    /// 等散落页边距。口径：左右 = 内容/卡片边缘到屏幕（或侧栏）边缘；
    /// 上 = 滚动内容上 inset（根页安全区下到首个标题/顶栏、二级页导航栏下
    /// 到首个内容）；下 = 安全区/底栏预留之外的滚动内容下 inset。
    /// 例外不吃这组 token：横向滚动容器（内容 inset 由容器自己管）、
    /// 浮动栏/迷你播放器/CTA overlay 的避让 clearance、卡片/行内边距、
    /// 分区间距、空状态居中留白、sheet 内部、阅读器正文版心。
    /// component-internal optical gaps (5/6/10) stay literal where tuned to a glyph.
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
        /// 统一页面边距（「我的」页实际值）：左右 16、上 8、下 24。
        static let page: CGFloat = 16
        static let pageTop: CGFloat = 8
        static let pageBottom: CGFloat = 24
        static let pageLeading: CGFloat = page
        static let pageTrailing: CGFloat = page
    }

    /// Corner-radius ladder (audit: 8/12/16/20, plus tag/sheet ends).
    enum Radius {
        static let xs: CGFloat = 6
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }

    /// Type ladder for generic components. Legacy 12/13/14/16/19 literals in
    /// page code converge here in later batches (snapping them needs device checks).
    enum FontSize {
        static let caption: CGFloat = 11
        static let footnote: CGFloat = 12
        static let chipSmall: CGFloat = 12.5
        static let chip: CGFloat = 13.5
        static let body: CGFloat = 15
        static let headline: CGFloat = 17
        static let title: CGFloat = 20
        static let display: CGFloat = 24
    }

    /// 全站海报尺寸 token（竖版 3:4 / 横版 16:9 各自统一，不再各页写死宽高）。
    /// 用户定版（2026-12-24）：除顶部横向 hero 大图（Wide.large）外，竖版
    /// 海报统一按直播网格档——standard 132 宽为网格目标宽，列数由
    /// `gridColumns` 按容器宽反推：手机 3 列、iPad 竖屏约 4 列、iPad 横屏
    /// 约 6 列；网格/货架/继续观看/收藏同为这一档，不再各场景大小不一。
    /// 列表行 thumb、紧凑小卡 small、详情 large 属不同场景保留层级但靠拢。
    /// 横版 standard 176×99、large 取原平板 hero 230/320。
    enum Poster {
        /// 竖版海报宽高比（宽/高），全站唯一。
        static let aspect: CGFloat = 3 / 4
        /// 长竖海报（人人 2:3）：模式网格专用档，不与 3:4 混排同列。
        static let tallAspect: CGFloat = 2 / 3
        /// 竖屏视频封面（9:16，抖音类卡片）。
        static let verticalAspect: CGFloat = 9 / 16
        /// 横版封面宽高比（宽/高），全站唯一（原 16:10 与 16:9 混用统一到 16:9，
        /// 含 B站横版卡与聚合直播卡；上游 MyDouyin tile 是 16:10，这里按全站
        /// 场景统一收敛，直播/横版同为 16:9）。
        static let wideAspect: CGFloat = 16 / 9
        /// B站横版卡/聚合直播 tile 原样 16:10（上游 MyDouyin 规格，海报统一时被改 16:9 后恢复）。
        static let tileAspect: CGFloat = 16 / 10
        /// 方形封面（音乐/音频/图文九宫格）。
        static let squareAspect: CGFloat = 1
        /// 列表行缩略图（榜单行/历史行/搜索行等）。
        static let thumb = CGSize(width: 54, height: 72)
        /// 小卡横滑行（我的页继续观看/观看历史/收藏等）。
        static let small = CGSize(width: 76, height: 76 / aspect)
        /// 标准海报（直播网格档）：竖版网格目标宽、货架、继续观看、收藏、详情（手机）。
        static let standard = CGSize(width: 132, height: 132 / aspect)
        /// 大海报：详情 / hero 竖版。手机与 standard 同宽，平板才放大一档。
        static func large(_ tier: SizeTier) -> CGSize {
            let w: CGFloat = switch tier {
            case .compact: 132
            case .medium: 148
            case .expanded: 168
            }
            return CGSize(width: w, height: w / aspect)
        }

        /// 竖版网格列数（全站唯一公式）：按 standard 目标宽反推并四舍五入，
        /// 手机 3 列、iPad 竖屏约 4 列、iPad 横屏约 6 列；minCols 保底窄窗。
        static func gridColumns(containerWidth: CGFloat, spacing: CGFloat = 10,
                                minCols: Int = 3) -> Int {
            max(minCols, Int(((containerWidth + spacing) / (standard.width + spacing)).rounded()))
        }

        /// 横版封面（16:9）档位，与竖版分开但同样全站统一。
        enum Wide {
            /// 频道台标框（IPTV 列表行，台标本身比例不一，只定框）。
            static let logo = CGSize(width: 40, height: 28)
            /// 小横缩略图（消息/附件列表行）。
            static let small = CGSize(width: 80, height: 80 / Poster.wideAspect)
            /// 列表行横缩略图（详情嵌套列表等）。
            static let thumb = CGSize(width: 128, height: 72)
            /// 标准横封面：横版网格、横版货架（手机）、hero（手机）。
            static let standard = CGSize(width: 176, height: 99)
            /// 大横封面：平板 hero / 平板详情。
            static func large(_ tier: SizeTier) -> CGSize {
                let w: CGFloat = switch tier {
                case .compact: 176
                case .medium: 230
                case .expanded: 320
                }
                return CGSize(width: w, height: w / Poster.wideAspect)
            }
        }

        /// 方形封面档位（音乐专辑/歌单、音频专辑、图文缩略图）。
        /// 同场景同规格：列表行一律 row，详情 hero 一律 hero，
        /// 不再出现 56/60、188/196、210/224 这类同场景双规格。
        enum Square {
            /// 小方缩略图（消息行图片）。
            static let thumb = CGSize(width: 54, height: 54)
            /// 紧凑列表行封面（统一资料库音乐行）。
            static let denseRow = CGSize(width: 46, height: 46)
            /// 列表行封面（歌单行/喜欢行/播放头）。
            static let row = CGSize(width: 56, height: 56)
            /// 音频行封面（喜马拉雅专辑行，上游 AudioRowCell 64）与拼贴小图。
            static let audioRow = CGSize(width: 64, height: 64)
            /// 卡片封面（榜单卡/拼贴容器）。
            static let card = CGSize(width: 96, height: 96)
            /// 黑胶唱片封面（正在播放装饰盘）。
            static let vinyl = CGSize(width: 112, height: 112)
            /// 歌手详情圆形头像封面（手机/平板同规格）。
            static let artistHero = CGSize(width: 192, height: 192)
            /// 专辑详情 / 乐签 hero 封面（手机/平板同规格）。
            static let hero = CGSize(width: 210, height: 210)
        }

        /// 书封档位（小说 0.71 宽高比，与海报 3:4 分开但全站统一）。
        enum Book {
            static let aspect: CGFloat = 0.71
            /// 列表行书封（书架行/探索行/阅读信息面板）。
            static let thumb = CGSize(width: 54, height: 54 / aspect)
            /// 小卡书封（探索领奖台）。
            static let small = CGSize(width: 76, height: 76 / aspect)
            /// 继续阅读 hero 书封。
            static let hero = CGSize(width: 82, height: 82 / aspect)
            /// 详情头书封（书源详情/插件小说详情同规格）。
            static let standard = CGSize(width: 108, height: 108 / aspect)
            /// 阅读启动大书封。
            static let large = CGSize(width: 168, height: 168 / aspect)
        }

        /// Top 10 榜单卡（Netflix 风格，照 MyDouyin RankedPosterCardCell）：
        /// 卡宽手机 154 / 宽屏 168，海报左移 34 给描边数字让位，
        /// 数字右缘压进海报 5、底缘低于海报底 7，标题与海报左对齐 +2。
        enum Ranked {
            static func cardWidth(wide: Bool) -> CGFloat { wide ? 168 : 154 }
            /// 海报左移量（数字占位）。
            static let posterLeading: CGFloat = 34
            /// 数字框宽 = 左移量 + 压海报量。
            static let numeralWidth: CGFloat = 39
            /// 数字底缘低于海报底的量。
            static let numeralBottomDrop: CGFloat = 7
            /// 描边数字字号（monospacedDigit heavy）。
            static let numeralFontSize: CGFloat = 58
        }

        /// 横滑货架卡宽：竖版与网格同档（standard），不再单独一档；
        /// 方/横版照上游 shelf layout，宽屏放大一档。
        enum Shelf {
            static func posterWidth(wide: Bool) -> CGFloat { Poster.standard.width }
            static func squareWidth(wide: Bool) -> CGFloat { wide ? 156 : 138 }
            static func wideWidth(wide: Bool, container: CGFloat) -> CGFloat {
                wide ? 304 : min(268, container * 0.70)
            }
        }
    }

    /// Press feedback: two tiers only (audit P1-4). `PressScale` snaps any
    /// legacy scale value to the nearest tier, so call sites converge centrally.
    enum Press {
        static let regular: CGFloat = 0.97
        static let icon: CGFloat = 0.92
    }

    /// 空 / 加载 / 错误文案定式（audit P1-6）：空态「暂无X」、搜索无果
    /// 「没有找到X」、错误「X加载失败」+「重试」、加载「加载中…」。
    /// `DSEmptyState` 在入口把旧式「还没有X」归一到「暂无X」，存量调用点
    /// 无需逐个改文案；新代码用下面的构造或 `DSEmptyState.empty/error`。
    enum StateCopy {
        static let loading = "加载中…"
        static let retry = "重试"
        static func empty(_ subject: String) -> String { "暂无\(subject)" }
        static func noResults(_ subject: String) -> String { "没有找到\(subject)" }
        static func loadFailed(_ subject: String) -> String { "\(subject)加载失败" }
        static func normalizedEmptyTitle(_ title: String) -> String {
            for prefix in ["还没有", "还没", "没有任何"] where title.hasPrefix(prefix) {
                return "暂无" + title.dropFirst(prefix.count)
            }
            return title
        }
    }

    /// One spring for selection changes (tabs, segments, chips) and one for panels / bars.
    static let select = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let panel = Animation.spring(response: 0.42, dampingFraction: 0.88)
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.8)
    /// Continuity curves: fast-start, slow-settle cubic-bezier(0.32, 0.72, 0, 1).
    static let continuityExpand = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.50)
    static let continuityDrawer = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.38)
    static let continuityCapsule = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.42)
    /// Item stagger interval (25ms) for menus and drawers.
    static let continuityStagger: Double = 0.025
    /// Reduce Motion: opacity-only 150ms fade instead of springs or displacement.
    static func motion(_ a: Animation, reduce: Bool) -> Animation { reduce ? .easeOut(duration: 0.15) : a }
    /// Reduce Motion geometry guard: returns `nil` under Reduce Motion so layout/offset/scale snap without interpolation.
    static func geometryMotion(_ a: Animation, reduce: Bool) -> Animation? { reduce ? nil : a }
    /// Reduce Motion transition fallback: opacity-only fade without slide/scale.
    static func transition(_ standard: AnyTransition, reduce: Bool) -> AnyTransition { reduce ? .opacity : standard }

    @MainActor private static let selectionHaptic = UISelectionFeedbackGenerator()
    /// Haptic tick for a meaningful selection (segment, tab, switch, reader theme). Never on plain navigation.
    @MainActor static func tick() { selectionHaptic.selectionChanged() }

    /// Puts the keyboard away.
    @MainActor static func endEditing() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }

    /// Spaced numbers like the spec: "512.6 万", "全 82 集".
    static func count(_ n: Int) -> String {
        if n >= 100_000_000 { return String(format: "%.1f 亿", Double(n) / 100_000_000) }
        if n >= 10_000 { return String(format: "%.1f 万", Double(n) / 10_000) }
        return "\(n)"
    }
    static func episodes(_ s: HGSeries) -> String? {
        if let sub = s.subtitle, sub.contains("更新至") || sub.hasPrefix("全") { return spaced(sub) }
        if s.source.isLongVideo { return s.duration > 0 ? Fmt.clock(s.duration) : s.episodeCount > 1 ? "全 \(s.episodeCount) 集" : nil }
        return s.episodeCount > 0 ? "全 \(s.episodeCount) 集" : nil
    }
    /// "更新至24集" → "更新至 24 集".
    static func spaced(_ t: String) -> String {
        var out = "", prevDigit: Bool? = nil
        for ch in t {
            let d = ch.isNumber || ch == "."
            if let p = prevDigit, p != d, ch != " ", out.last != " " { out.append(" ") }
            out.append(ch); prevDigit = ch == " " ? nil : d
        }
        return out
    }
    /// Grid subtitle: "512.6 万热度", else "都市 · 玄幻", else the episode count.
    static func heat(_ s: HGSeries) -> String {
        if s.source.isLongVideo { return Fmt.meta(s) }
        if s.playCount > 0 { return count(s.playCount) + "热度" }
        return genres(s) ?? episodes(s) ?? ""
    }
    static func genres(_ s: HGSeries, _ n: Int = 2) -> String? {
        let g = s.tags.prefix(n).joined(separator: " · ")
        return g.isEmpty ? nil : g
    }
    /// Home shelf subtitle: "悬疑 · 96 集".
    static func shelfMeta(_ s: HGSeries) -> String {
        if s.source.isLongVideo { return Fmt.meta(s) }
        let parts = [s.tags.first, s.episodeCount > 0 ? "\(s.episodeCount) 集" : nil].compactMap { $0 }
        return parts.isEmpty ? heat(s) : parts.joined(separator: " · ")
    }
}

// MARK: - Type

/// Spec pt size that follows Dynamic Type.
private struct DSFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight
    /// 界面角色：设了局部字体覆盖时优先用它，否则跟随全局字号倍率。
    let role: FontRole?
    init(_ size: CGFloat, _ weight: Font.Weight, _ style: Font.TextStyle, role: FontRole?) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
        self.role = role
    }
    @ViewBuilder func body(content: Content) -> some View {
        let scaledSize = AppTextStore.scaled(size, role: role)
        let resolvedWeight = AppTextStore.weight(weight, role: role)
        let resolvedFamily: String? = {
            switch AppTextStore.familyResolution(role: role) {
            case .custom(let family): return family
            case .system: return nil
            case .inherit: return AppFontStore.activeFamily
            }
        }()
        if let family = resolvedFamily {
            content.font(.custom(family, size: scaledSize).weight(resolvedWeight))
        } else {
            content.font(.system(size: scaledSize, weight: resolvedWeight))
        }
    }
}

extension View {
    /// System font at the spec's pt size, scaled with Dynamic Type（再乘全局字号倍率 / 角色覆盖）。
    func dsFont(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body, role: FontRole? = nil) -> some View {
        modifier(DSFont(size, weight, style, role: role))
    }
}

// MARK: - Surfaces

/// `.card`: card fill + 1 px border; light mode adds the soft drop shadow.
private struct DSCardGround: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.onGlass) private var onGlass
    @Environment(\.appVisualTheme) private var visualTheme
    /// 读 environment 而非静态单例：滑杆拖动时本修饰器被失效重绘，
    /// 否则输入未变、body 被 SwiftUI 跳过，卡片透明度永远停在旧值。
    @Environment(\.stvCardOpacity) private var cardOpacity
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let ground = STVTheme.card(opacity: cardOpacity)
        content.background {
            // The shadow is part of the static ground shape. A `.shadow` on the live content made every card an
            // offscreen pass per frame while scrolling, in dark mode too (where it is fully transparent).
            if onGlass && !STVTheme.backgroundActive {
                // Inside a glass sheet a card is only a quiet fill, so the sheet stays one piece of glass.
                // 自定义背景开启时改走卡片 token：否则弹窗内分组卡恒定 ~0.06 alpha，滑杆对它不起作用。
                shape.fill(STVTheme.glass)
            } else if scheme == .light {
                shape.fill(ground.shadow(.drop(color: STVTheme.shadowSoft, radius: 14, y: 10)))
            } else {
                shape.fill(ground)
            }
            if !onGlass || contrast == .increased {
                if visualTheme == .liquidGlass {
                    shape.strokeBorder(
                        contrast == .increased ? STVTheme.secondary.opacity(0.5) : STVTheme.cardBorder,
                        lineWidth: 0.8
                    )
                } else {
                    shape.strokeBorder(
                        contrast == .increased ? STVTheme.secondary.opacity(0.5) : STVTheme.cardBorder,
                        style: StrokeStyle(lineWidth: 1.05, lineCap: .round, dash: [6, 4])
                    )
                }
            }
        }
    }
}

/// Floating glass bar. Only the pre-iOS 26 fallback needs a drop shadow: the system material lifts itself.
private struct DSBarGround: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.liquidGlass(corner: radius)
        } else {
            content.liquidGlass(corner: radius).shadow(color: STVTheme.barShadow, radius: 15, y: 10)
        }
    }
}

/// Root pages without a header: transparent at rest (ambient glow shows), frosted fade under the status bar once it scrolls.
private struct StatusFade: ViewModifier {
    @State private var scrolled = false
    func body(content: Content) -> some View {
        content
            .compatOnScrolled(threshold: 6) { if scrolled != $0 { scrolled = $0 } }
            .overlay(alignment: .top) {
                Color.clear.frame(height: 2).frame(maxWidth: .infinity)
                    .background { LiquidEdgeFade(visible: scrolled) }
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// On a root page's ScrollView (its content carries `compatScrollContent()`).
    func dsStatusFade() -> some View { modifier(StatusFade()) }
    func dsCard(_ radius: CGFloat = DS.Radius.xl) -> some View { modifier(DSCardGround(radius: radius)) }
    /// Floating glass bar (tab bar, sticky filter strip, play bar).
    func dsBar(_ radius: CGFloat) -> some View { modifier(DSBarGround(radius: radius)) }
    /// Pinned header: frosted backdrop dissolving below the bar (no hairline, no slab).
    func dsPinned(_ on: Bool) -> some View { background { LiquidEdgeFade(visible: on) } }
    /// 环境光已上移 RootTabView 全局根层（全页一层，含 liquidTopBar 页；
    /// 自定义背景开启时让位背景图，液态玻璃/涂鸦主题一致）。此修饰器保留为
    /// 空操作兼容存量调用点，`cool` 参数不再区分冷暖（根层统一暖光档）。
    func dsAmbient(cool: Bool = false) -> some View { self }
}

/// radial-gradient(130% 100% at 25% -8%, c0 0, c1 36–40 %, transparent 72 %) over the top 380 pt.
struct AmbientGlow: View {
    var cool = false
    /// 环境光由当前强调色派生；观察 store 保证换色后立即重绘，不残留旧色光晕。
    @ObservedObject private var accent = AppAccentStore.shared
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h: CGFloat = 380
            let c = cool ? STVTheme.ambientCool : STVTheme.ambientWarm
            RadialGradient(stops: [.init(color: c[0], location: 0), .init(color: c[1], location: cool ? 0.40 : 0.36),
                                   .init(color: c[1].opacity(0), location: 0.72)],
                           center: .center, startRadius: 0, endRadius: h)
                .frame(width: h * 2, height: h * 2)
                .scaleEffect(x: 1.3 * w / h, y: 1)
                .position(x: 0.25 * w, y: -0.08 * h)
        }
        .frame(height: 380)
        .clipped()
    }
}

// MARK: - Level 1: underline text tabs (`.ttabs`)

struct UnderlineTabs<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let label: (T) -> String
    var small = false
    var idPrefix = "tabs"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: small ? 24 : 22) {
            ForEach(items, id: \.self) { it in
                let on = it == selection
                Button { if !on { DS.tick(); withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { selection = it } } } label: {
                    UnderlineTabLabel(title: label(it), on: on, small: small)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(idPrefix).\(label(it))")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(height: small ? DS.Metric.tabSmallHeight : DS.Metric.tabHeight, alignment: small ? .center : .bottom)
    }
}

/// Level-1 频道 tab 标签唯一实现（首页频道 / 找剧模式 / 小说分组共用）：
/// 选中 20pt 粗体 + 手绘波浪下划线（28×5 蜡笔波），未选中 16.5pt 次要色；
/// `small` 为同实现的小一档（18/15，下划线 24×3），给小说分组等次级频道条。
struct UnderlineTabLabel: View {
    let title: String
    let on: Bool
    var small = false
    var ink: Color = STVTheme.text
    var inkOff: Color = STVTheme.secondary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let activeSize: CGFloat = small ? 18 : DS.FontSize.title
        let idleSize: CGFloat = small ? 15 : 16.5
        // Hidden sizer + scaled overlays: morph without CoreText clipping CJK mid-spring.
        Text(title)
            .font(.stv(on ? activeSize : idleSize, weight: on ? .bold : .regular))
            .lineLimit(1)
            .fixedSize()
            .hidden()
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .font(.stv(activeSize, weight: .bold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .fixedSize()
                    .scaleEffect((on || reduceMotion) ? 1 : idleSize / activeSize, anchor: .bottomLeading)
                    .opacity(on ? 1 : 0)
            }
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .font(.stv(idleSize, weight: .regular))
                    .foregroundStyle(inkOff)
                    .lineLimit(1)
                    .fixedSize()
                    .scaleEffect((on && !reduceMotion) ? activeSize / idleSize : 1, anchor: .bottomLeading)
                    .opacity(on ? 0 : 1)
            }
            .accessibilityLabel(title)
            .padding(.bottom, 7)
            .overlay(alignment: .bottomLeading) {
                if on {
                    YMCrayonWave(waves: 2)
                        .stroke(STVTheme.accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                        .frame(width: small ? 24 : 28, height: 5)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
    }
}

// MARK: - Level 2: segmented control (`.seg`)

/// Capsule track with one sliding thumb. The thumb is a single Liquid Glass piece that travels between segments
/// (plain fill when the control itself sits on glass).
struct SegmentedTabs<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let label: (T) -> String
    var idPrefix = "seg"
    @Environment(\.onGlass) private var onGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.appVisualTheme) private var visualTheme
    @State private var capsuleStretching = false
    @State private var stretchToken = 0

    private var index: Int { items.firstIndex(of: selection) ?? 0 }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { it in
                let on = it == selection
                Button {
                    guard !on else { return }
                    DS.tick()
                    withAnimation(DS.motion(DS.continuityCapsule, reduce: reduceMotion)) { selection = it }
                    triggerCapsuleStretch()
                } label: {
                    Text(label(it))
                        .font(.stv(DS.FontSize.chip, weight: on ? .bold : .medium))
                        .foregroundStyle(on ? STVTheme.text : STVTheme.secondary)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(idPrefix).\(label(it))")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background { thumb }
        .padding(3.5)
        .frame(height: DS.Metric.segmentedHeight)
        .background(STVTheme.glass, in: Capsule())
        .overlay {
            let rim = contrast == .increased ? STVTheme.secondary.opacity(0.5) : STVTheme.glassBorder
            if visualTheme == .liquidGlass {
                Capsule().strokeBorder(rim, lineWidth: 0.8)
            } else {
                Capsule().strokeBorder(rim, style: StrokeStyle(lineWidth: 0.95, lineCap: .round, dash: [5, 3.5]))
            }
        }
    }

    private func triggerCapsuleStretch() {
        guard !reduceMotion else { return }
        stretchToken &+= 1
        let token = stretchToken
        withAnimation(.easeOut(duration: 0.14)) { capsuleStretching = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            guard stretchToken == token else { return }
            withAnimation(DS.continuityCapsule) { capsuleStretching = false }
        }
    }

    private var thumb: some View {
        GeometryReader { g in
            let w = g.size.width / CGFloat(max(items.count, 1))
            Capsule()
                .fill(STVTheme.thumb)
                .overlay(
                    Capsule().strokeBorder(
                        visualTheme == .liquidGlass ? Color.white.opacity(0.28) : STVTheme.hairline,
                        lineWidth: 0.7
                    )
                )
                .shadow(color: STVTheme.shadowThumb, radius: 4, y: 1.5)
                .scaleEffect(
                    x: (capsuleStretching && !reduceMotion) ? 1.12 : 1.0,
                    y: (capsuleStretching && !reduceMotion) ? 0.85 : 1.0
                )
                .frame(width: w)
                .offset(x: w * CGFloat(index))
                .transaction { if reduceMotion { $0.animation = nil } }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Level 3: tone chips (`.chip`)

struct ToneChipStyle: ButtonStyle {
    var on: Bool
    /// "全部" / range chips: neutral thumb when selected instead of the accent tint.
    var neutral = false
    var small = false
    /// Chips in a floating header: Liquid Glass capsules. Chips inside scrolling content stay plain fills.
    var floating = false
    func makeBody(configuration: Configuration) -> some View {
        ToneChipBody(label: configuration.label, on: on, neutral: neutral, small: small, floating: floating, pressed: configuration.isPressed)
    }
}

private struct ToneChipBody<L: View>: View {
    let label: L
    let on: Bool
    let neutral: Bool
    let small: Bool
    let floating: Bool
    let pressed: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.onGlass) private var onGlass
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appVisualTheme) private var visualTheme

    private var fill: Color {
        if on { return neutral ? STVTheme.thumb : STVTheme.accentSoft }
        return pressed ? STVTheme.glassBorder : STVTheme.glass
    }
    private var fg: Color {
        if on { return neutral ? STVTheme.text : STVTheme.accent }
        return pressed ? STVTheme.text : STVTheme.secondary
    }
    private var rim: Color {
        if on { return neutral ? STVTheme.cardBorder : STVTheme.accentLine }
        return contrast == .increased ? STVTheme.secondary.opacity(0.5) : STVTheme.hairline
    }

    var body: some View {
        label
            .dsFont(small ? DS.FontSize.chipSmall : DS.FontSize.chip, on ? .bold : .medium, relativeTo: .subheadline)
            .foregroundStyle(fg)
            .lineLimit(1)
            .padding(.horizontal, small ? DS.Space.md : 14)
            .frame(minHeight: small ? DS.Metric.chipSmallHeight : DS.Metric.chipHeight)
            .modifier(Ground(glass: floating && !onGlass && (!on || visualTheme == .liquidGlass), on: on, neutral: neutral, doodle: visualTheme == .doodle, fill: fill, rim: rim))
            .contentShape(Capsule())
            .scaleEffect((pressed && !reduceMotion) ? DS.Press.regular : 1)
            .opacity(enabled ? 1 : 0.38)
            .animation(DS.motion(DS.press, reduce: reduceMotion), value: pressed)
    }

    private struct Ground: ViewModifier {
        let glass: Bool, on: Bool, neutral: Bool, doodle: Bool
        let fill: Color, rim: Color
        func body(content: Content) -> some View {
            if glass {
                content.liquidGlassCapsule(tone: on && !neutral ? .tinted(STVTheme.accentSoft) : .regular, interactive: true)
            } else {
                content.background {
                    Capsule().fill(on && neutral ? AnyShapeStyle(fill.shadow(.drop(color: STVTheme.shadowThumb, radius: 3, y: 1.5))) : AnyShapeStyle(fill))
                    if on || !doodle {
                        Capsule().strokeBorder(rim, lineWidth: on ? 1.0 : 0.8)
                    } else {
                        Capsule().strokeBorder(rim, style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [4.5, 3.5]))
                    }
                }
            }
        }
    }
}

/// Chip with an inline count (`.chip em`).
struct CountLabel: View {
    let title: String
    let count: Int
    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Text("\(count)").font(.stv(DS.FontSize.footnote, weight: .medium)).opacity(0.72)
        }
    }
}

/// One horizontally scrolling row of tone chips; the right edge fades out when the row overflows.
struct ChipRow<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let label: (T) -> String
    /// Items rendered with the neutral selected look ("全部").
    var neutral: (T) -> Bool = { _ in false }
    var fade = true
    var small = false
    /// Floating-header chips (Liquid Glass capsules) vs in-content plain fills.
    var floating = false
    var leading: CGFloat = DS.Space.page
    var idPrefix = "chip"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                // Lazy: a dimension can carry 40+ options and several rows sit in one panel.
                LazyHStack(spacing: DS.Space.sm) {
                    ForEach(items, id: \.self) { it in
                        Button { guard it != selection else { return }; DS.tick(); withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { selection = it } } label: { Text(label(it)) }
                            .buttonStyle(ToneChipStyle(on: it == selection, neutral: neutral(it), small: small, floating: floating))
                            .id(it)
                            .accessibilityIdentifier("\(idPrefix).\(label(it))")
                            .accessibilityAddTraits(it == selection ? .isSelected : [])
                    }
                }
                .padding(.leading, leading).padding(.trailing, DS.Space.xxl)
                // The scroll view and the fade mask clip to the row; this margin keeps the selected neutral chip's
                // shadow (`.chip.all.on`) inside them, and the negative padding below gives the space back.
                .padding(.vertical, 6)
            }
            .compatScrollBounceBasedOnSize(axes: .horizontal)
            .mask { if fade { FadeMask() } else { Color.black } }
            .padding(.vertical, -6)
            .compatOnChange(of: selection) { it in withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { proxy.scrollTo(it, anchor: .center) } }
        }
    }
}

/// `.chips.fade`: opaque to 84 %, then fades to the right edge.
struct FadeMask: View {
    var body: some View {
        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
    }
}

// MARK: - Buttons

/// `.cbtn`: round glass button (`.acc` accent glyph, `.ov` over imagery).
struct RoundIconButton: View {
    enum Tone { case glass, accent, overlay }
    let systemName: String
    var tone: Tone = .glass
    var size: CGFloat = DS.Metric.iconButtonSize
    var action: () -> Void
    @Environment(\.onGlass) private var onGlass
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).font(.stv(size * 0.40, weight: .semibold))
                .foregroundStyle(tone == .accent ? STVTheme.accent : tone == .overlay ? .white : STVTheme.text)
                .frame(width: size, height: size)
                .modifier(LiquidCircleGround(onGlass: onGlass, onMedia: tone == .overlay))
                // 44 pt target around the smaller visual.
                .contentShape(Circle().inset(by: min(0, (size - 44) / 2)))
        }
        .buttonStyle(GlassPress())
    }
}

/// `.capbtn`: menu capsule (`DS.Metric.menuHeight`, 40 pt) with an optional leading / trailing icon.
struct CapsuleLabel: View {
    let title: String
    var icon: String? = nil
    var trailingIcon: String? = nil
    @Environment(\.onGlass) private var onGlass
    @Environment(\.appVisualTheme) private var visualTheme
    var body: some View {
        let label = HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.secondary) }
            Text(title).font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1)
            if let trailingIcon { Image(systemName: trailingIcon).font(.stv(DS.FontSize.caption, weight: .semibold)).foregroundStyle(STVTheme.secondary) }
        }
        .padding(.horizontal, 14).frame(minHeight: DS.Metric.menuHeight)
        .contentShape(Capsule())
        if onGlass {
            label
                .background(Capsule().fill(STVTheme.glass))
                .overlay(Capsule().strokeBorder(STVTheme.hairline, style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [5, 3.5])))
        } else {
            label.ymControlSurface(Capsule(style: .continuous), floating: true)
        }
    }
}

/// `.btn`: accent / white(ink) capsule button; `small` is the 32 pt variant.
/// `glass`: the primary action of a detail page, in the content or floating — tinted Liquid Glass instead of a flat fill.
struct PillButtonLabel: View {
    enum Tone { case accent, ink, white }
    let title: String
    var icon: String? = nil
    var tone: Tone = .accent
    var small = false
    var height: CGFloat? = nil
    var expand = false
    var glass = false
    @Environment(\.onGlass) private var onGlass
    private var fill: Color { tone == .accent ? STVTheme.accent : tone == .ink ? STVTheme.text : Color.white }
    var body: some View {
        let h = height ?? (small ? DS.Metric.pillButtonSmallHeight : DS.Metric.pillButtonHeight)
        let label = HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.stv(small ? 10.5 : DS.FontSize.chipSmall, weight: .bold)) }
            Text(title).font(.stv(small ? 13 : 15.5, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(tone == .accent ? STVTheme.onAccent : tone == .ink ? STVTheme.bgSolid : Color(red: 0.039, green: 0.039, blue: 0.047))
        .padding(.horizontal, small ? 14 : 22)
        .frame(maxWidth: expand ? .infinity : nil)
        .frame(height: h)
        .contentShape(Capsule())
        if glass && !onGlass { label.liquidGlassCapsule(tone: .tinted(fill), interactive: true) } else { label.background(Capsule().fill(fill)) }
    }
}

/// Secondary action next to a `PillButtonLabel`: neutral fill, same metrics.
struct PillButtonPlain: View {
    let title: String
    var icon: String? = nil
    var height: CGFloat = DS.Metric.pillButtonHeight
    var expand = true
    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.stv(14, weight: .semibold)) }
            Text(title).font(.stv(16, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(STVTheme.text)
        .padding(.horizontal, DS.Space.page)
        .frame(maxWidth: expand ? .infinity : nil)
        .frame(height: height)
        .background(Capsule().fill(STVTheme.glass))
        .contentShape(Capsule())
    }
}

/// Press feedback, two tiers only: `DS.Press.regular` (0.97, cards/rows/buttons)
/// and `DS.Press.icon` (0.92, small icon buttons). Legacy call sites passing
/// 0.88–0.99 snap to the nearest tier here, so ~380 call sites converge
/// centrally without touching every page (audit P1-4).
struct PressScale: ButtonStyle {
    var scale: CGFloat = DS.Press.regular
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var tier: CGFloat { scale <= 0.94 ? DS.Press.icon : DS.Press.regular }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect((configuration.isPressed && !reduceMotion) ? tier : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(DS.motion(DS.press, reduce: reduceMotion), value: configuration.isPressed)
    }
}

/// Press feedback for buttons whose label is interactive Liquid Glass. The system material already lights up and stretches
/// under the finger on iOS 26; fading or squeezing it hard on top of that would flatten the glass.
struct GlassPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, *) {
            configuration.label
                .scaleEffect((configuration.isPressed && !reduceMotion) ? DS.Press.regular : 1)
                .animation(DS.motion(DS.press, reduce: reduceMotion), value: configuration.isPressed)
        } else {
            configuration.label
                .scaleEffect((configuration.isPressed && !reduceMotion) ? DS.Press.regular : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .animation(DS.motion(DS.press, reduce: reduceMotion), value: configuration.isPressed)
        }
    }
}

// MARK: - Navigation bar (`.nav`)

struct DSNavBar<Leading: View, Trailing: View>: View {
    var title: String
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    var body: some View {
        DSNavBarLayout {
            Text(title).dsFont(DS.FontSize.headline, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text).lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("nav.title")
            HStack(spacing: DS.Space.sm) { leading }
            LiquidGlassGroup(spacing: DS.Space.sm) { HStack(spacing: DS.Space.sm) { trailing } }
        }
        .frame(height: DS.Metric.navBarHeight)
        .padding(.horizontal, DS.Space.page).padding(.top, 2).padding(.bottom, DS.Space.sm)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// Centers the title on screen whenever leading & trailing items leave enough room; if trailing actions are wide
/// (e.g. a 4-icon glass capsule), centers the title within the open gap between leading and trailing so it never overlaps.
private struct DSNavBarLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? 44)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let titleView = subviews[0]
        let leadingView = subviews[1]
        let trailingView = subviews[2]

        let leadSize = leadingView.sizeThatFits(.unspecified)
        let trailSize = trailingView.sizeThatFits(.unspecified)

        leadingView.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(leadSize))
        trailingView.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(trailSize))

        let gap: CGFloat = 10
        let leftLimit = bounds.minX + (leadSize.width > 0 ? leadSize.width + gap : 0)
        let rightLimit = bounds.maxX - (trailSize.width > 0 ? trailSize.width + gap : 0)
        let availW = max(0, rightLimit - leftLimit)
        guard availW > 0 else { return }

        let titleSize = titleView.sizeThatFits(ProposedViewSize(width: availW, height: bounds.height))
        let fittedW = min(titleSize.width, availW)
        let screenCenteredX = bounds.midX - fittedW / 2
        let titleX: CGFloat
        if screenCenteredX >= leftLimit && (screenCenteredX + fittedW) <= rightLimit {
            titleX = screenCenteredX
        } else {
            titleX = leftLimit + (availW - fittedW) / 2
        }
        titleView.place(
            at: CGPoint(x: titleX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: fittedW, height: bounds.height)
        )
    }
}

extension DSNavBar where Trailing == EmptyView {
    init(title: String, @ViewBuilder leading: () -> Leading) { self.title = title; self.leading = leading(); self.trailing = EmptyView() }
}

/// The back button every sub-page uses.
struct DSBackButton: View {
    var tone: RoundIconButton.Tone = .glass
    var action: () -> Void
    var body: some View {
        RoundIconButton(systemName: "chevron.left", tone: tone, size: DS.Metric.iconButtonSize, action: action).accessibilityLabel("返回").accessibilityIdentifier("nav.back")
    }
}

/// Trailing bar action: one obsidian/paper dashed capsule (text) or circle (icon).
struct DSBarButton: View {
    var title: String? = nil
    var systemName: String? = nil
    var tint: Color? = nil
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) { DSBarLabel(title: title, systemName: systemName, tint: tint) }
            .buttonStyle(GlassPress())
            .opacity(enabled ? 1 : 0.4)
    }
}

struct DSBarLabel: View {
    var title: String? = nil
    var systemName: String? = nil
    var tint: Color? = nil
    @Environment(\.onGlass) private var onGlass
    @Environment(\.appVisualTheme) private var visualTheme
    var body: some View {
        let label = Group {
            if let systemName { Image(systemName: systemName).font(.stv(16, weight: .semibold)) }
            else if let title { Text(title).font(.stv(14, weight: .semibold)).lineLimit(1).fixedSize() }
        }
        .foregroundStyle(tint ?? STVTheme.text)
        .padding(.horizontal, systemName == nil ? 14 : 0)
        .frame(minWidth: DS.Metric.iconButtonSize, minHeight: DS.Metric.iconButtonSize)
        .contentShape(Capsule())
        if onGlass {
            label
                .background(Capsule().fill(STVTheme.glass))
                .overlay {
                    if systemName != nil {
                        Capsule().strokeBorder(STVTheme.hairline, lineWidth: 0.8)
                    } else {
                        Capsule().strokeBorder(STVTheme.hairline, style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [5, 3.5]))
                    }
                }
        } else {
            label.ymControlSurface(Capsule(style: .continuous), floating: true)
        }
    }
}

private struct DSNavigation<T: View>: ViewModifier {
    let title: String
    var back: (() -> Void)?
    @ViewBuilder var trailing: () -> T
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        content
            .liquidTopBar(collapsible: false) {
                DSNavBar(title: title) {
                    DSBackButton { if let back { back() } else { dismiss() } }
                } trailing: { trailing() }
            }
            .background(STVTheme.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
    }
}

extension View {
    /// Sub-page chrome: floating glass back button, centred title, glass trailing actions. The navigation stack and its
    /// swipe-back are untouched, only the stock bar is replaced.
    func dsNavigation<T: View>(_ title: String, back: (() -> Void)? = nil, @ViewBuilder trailing: @escaping () -> T) -> some View {
        modifier(DSNavigation(title: title, back: back, trailing: trailing))
    }
    func dsNavigation(_ title: String, back: (() -> Void)? = nil) -> some View {
        modifier(DSNavigation(title: title, back: back, trailing: { EmptyView() }))
    }
}

// MARK: - Search bar (`.search`)

struct DSSearchBarLabel: View {
    var placeholder = "搜索你想看的作品"
    var ink: Color? = nil
    var body: some View {
        HStack(spacing: DS.Space.sm) {
            Image(systemName: "magnifyingglass").font(.stv(DS.FontSize.body, weight: .semibold))
            Text(placeholder).font(.stv(14.5, weight: .regular)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(ink ?? STVTheme.secondary)
    }
}

// MARK: - Section header (`.sech`)

struct DSSectionHeader<Trailing: View>: View {
    let title: String
    var note: String? = nil
    var inset: CGFloat = DS.Space.page
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.sm) {
            HStack(spacing: 5) {
                YMDoodleSparkle()
                    .fill(STVTheme.accent)
                    .frame(width: 11, height: 11)
                    .rotationEffect(.degrees(-10))
                Text(title).dsFont(19, .heavy, relativeTo: .title3, role: .title).foregroundStyle(STVTheme.text).accessibilityAddTraits(.isHeader)
                    .overlay(alignment: .bottomLeading) {
                        YMScribbleUnderline()
                            .stroke(STVTheme.accent.opacity(0.65), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .frame(width: 24, height: 4)
                            .offset(y: 4)
                    }
            }
            if let note { Text(note).dsFont(13, relativeTo: .footnote, role: .body).foregroundStyle(STVTheme.secondary) }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, inset)
    }
}

extension DSSectionHeader where Trailing == EmptyView {
    init(title: String, note: String? = nil, inset: CGFloat = DS.Space.page) { self.title = title; self.note = note; self.inset = inset; self.trailing = EmptyView() }
}

/// 各 tab 页大标题唯一实现（「我的」旧样式）：32pt heavy + 右上四角星 + 粉色波浪线。
/// 沉浸式顶栏（首页频道条 / 发现抖音流）无大标题，不套此组件。
/// 侧边栏模式下标题与左侧导航同名（找剧/我的/小说等）时自隐藏，避免重复；
/// 底部导航模式 sideNavigationTitles 为空集，照常显示。调用处仍需条件渲染
/// 本组件，才能连同外层 padding / VStack spacing 一起塌缩，不留空白。
struct DSPageTitle: View {
    let title: String
    var ink: Color = STVTheme.text
    /// 默认 32 = tab 页大标题；页内一级分区（如「我的」的「资料卡」）传 25：
    /// 高于 DSSectionHeader 的 19pt 分区标题、低于页大标题，星星与波浪线随字号等比缩放。
    var fontSize: CGFloat = 32
    @Environment(\.sideNavigationTitles) private var sideNavigationTitles
    @ViewBuilder var body: some View {
        if sideNavigationTitles.contains(title) {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(title).dsFont(fontSize, .heavy, relativeTo: fontSize >= 32 ? .largeTitle : .title2).foregroundStyle(ink)
                        .accessibilityAddTraits(.isHeader)
                    YMDoodleSparkle()
                        .fill(STVTheme.accent)
                        .frame(width: fontSize * 0.47, height: fontSize * 0.47)
                        .rotationEffect(.degrees(12))
                        .accessibilityHidden(true)
                }
                YMAnimatedWave(waves: 3, color: STVTheme.accent.opacity(0.75), lineWidth: 2.2, speed: 1.8, active: false)
                    .frame(width: fontSize * 1.94, height: 8)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// "全部 ›" link label (`.more`).
struct MoreLabel: View {
    var title = "全部"
    var icon: String? = nil
    var body: some View {
        HStack(spacing: 1) {
            if let icon { Image(systemName: icon).font(.stv(DS.FontSize.footnote, weight: .medium)).padding(.trailing, 3) }
            Text(title)
            if icon == nil { Image(systemName: "chevron.right").font(.stv(10, weight: .semibold)) }
        }
        .font(.stv(13)).foregroundStyle(STVTheme.secondary)
        .contentShape(Rectangle().inset(by: -10))
    }
}

// MARK: - Small labels

/// `.tag`: 20 pt neutral label.
struct DSTag: View {
    let text: String
    var body: some View {
        Text(text).font(.stv(DS.FontSize.caption)).foregroundStyle(STVTheme.secondary).lineLimit(1)
            .padding(.horizontal, DS.Space.sm).frame(height: 20)
            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.xs, style: .continuous))
    }
}

/// `.st`: status label (ok / warn / muted / accent).
struct DSStatus: View {
    enum Tone { case ok, warn, muted, accent }
    let text: String
    var tone: Tone
    var body: some View {
        let (fg, bg): (Color, Color) = switch tone {
        case .ok: (STVTheme.ok, STVTheme.okSoft)
        case .warn: (STVTheme.accentWarm, STVTheme.warmSoft)
        case .muted: (STVTheme.tertiary, STVTheme.glass)
        case .accent: (STVTheme.accent, STVTheme.accentSoft)
        }
        Text(text).font(.stv(DS.FontSize.caption, weight: .semibold)).foregroundStyle(fg).lineLimit(1)
            .padding(.horizontal, DS.Space.sm).frame(height: 20)
            .background(bg, in: RoundedRectangle(cornerRadius: DS.Radius.xs, style: .continuous))
    }
}

/// Source label on hero artwork: on the page colour, so it reads over any picture.
struct DSHeroTag: View {
    let text: String
    var trailingIcon: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            Text(text).font(.stv(DS.FontSize.footnote, weight: .semibold)).lineLimit(1)
            if let trailingIcon { Image(systemName: trailingIcon).font(.stv(9, weight: .bold)) }
        }
        .foregroundStyle(STVTheme.accent)
        .padding(.horizontal, DS.Space.sm).frame(height: 24)
        .background(STVTheme.bgSolid.opacity(0.84), in: Capsule())
        .overlay(Capsule().strokeBorder(STVTheme.accent.opacity(0.45), style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [3.5, 2.5])))
    }
}

/// `.bar`: 3 pt progress track. Scaled fill instead of a GeometryReader: it sits in scrolling cells.
struct DSProgressBar: View {
    var value: Double
    var height: CGFloat = 3
    var track: Color = STVTheme.glassBorder
    var tint: Color = STVTheme.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Capsule().fill(track)
            .overlay(alignment: .leading) {
                Rectangle().fill(tint).scaleEffect(x: min(max(value.isFinite ? value : 0, 0), 1), y: 1, anchor: .leading)
            }
            .clipShape(Capsule())
            .frame(height: height)
            .animation(DS.motion(.easeOut(duration: 0.3), reduce: reduceMotion), value: value)
            .accessibilityElement()
            .accessibilityValue("\(Int((min(max(value.isFinite ? value : 0, 0), 1) * 100).rounded()))%")
    }
}

/// `.mini`: small accent capsule action.
struct MiniButtonLabel: View {
    let title: String
    var tint: Color = STVTheme.accent
    var ground: Color = STVTheme.accentSoft
    var body: some View {
        Text(title).font(.stv(13, weight: .semibold)).foregroundStyle(tint).lineLimit(1)
            .padding(.horizontal, DS.Space.md).frame(height: 30)
            .background(Capsule().fill(ground))
            .contentShape(Capsule().inset(by: -7))
    }
}

/// `.dot` / `.lico`: tinted icon wells.
struct IconWell: View {
    let systemName: String
    var size: CGFloat = 34
    var corner: CGFloat? = nil
    var tint: Color = STVTheme.accent
    var ground: Color = STVTheme.accentSoft
    var body: some View {
        Image(systemName: systemName).font(.stv(size * 0.46, weight: .semibold)).foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(ground, in: RoundedRectangle(cornerRadius: corner ?? size / 2, style: .continuous))
            .overlay {
                if corner == nil {
                    YMScribbleCircle(seed: UInt64(abs(systemName.hashValue) % 83 + 5))
                        .stroke(tint.opacity(0.55), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
                        .padding(-1.5)
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Posters

extension View {
    /// 按 DS.Poster 档位定海报框（宽高成对引用 token，避免各页写死数字）。
    func dsPosterFrame(_ size: CGSize) -> some View {
        frame(width: size.width, height: size.height)
    }
}

/// Yimeng hand-drawn rank badge on posters: tilted gold crown for #1, scribble-circled medal for #2/#3, clean pill for #4+.
struct PosterRankNumeral: View {
    let rank: Int
    var body: some View {
        let accent: Color = switch rank {
        case 1: YMTheme.gold
        case 2: YMTheme.silver
        case 3: YMTheme.bronze
        default: Color.white.opacity(0.85)
        }
        VStack(spacing: -2) {
            if rank == 1 {
                YMCrownScribble()
                    .fill(YMTheme.gold)
                    .frame(width: 17, height: 10)
                    .rotationEffect(.degrees(-8))
                    .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
            }
            ZStack {
                Circle()
                    .fill(Color.black.opacity(rank <= 3 ? 0.68 : 0.52))
                if rank <= 3 {
                    YMScribbleCircle(seed: UInt64(rank * 31 + 7))
                        .stroke(accent, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        .padding(1)
                }
                Text("\(rank)")
                    .font(.stv(rank <= 3 ? 14 : DS.FontSize.chipSmall, weight: .black, design: .rounded))
                    .foregroundStyle(rank <= 3 ? accent : .white)
            }
            .frame(width: rank <= 3 ? 28 : 24, height: rank <= 3 ? 28 : 24)
        }
        .padding(.leading, 7)
        .padding(.top, rank == 1 ? 5 : 7)
    }
}

/// 3:4 poster with the bottom scrim, optional rank / 新剧 badges and the episode label (`.poster`).
struct PosterArt: View {
    let series: HGSeries
    var rank: Int? = nil
    var corner: CGFloat = DS.Radius.md
    var showEpisodes = true
    var body: some View {
        Color.clear
            .aspectRatio(series.isLandscapeCover ? DS.Poster.wideAspect : DS.Poster.aspect, contentMode: .fit)
            .overlay { CoverView(url: series.cover, corner: 0, maxPixelSize: series.isLandscapeCover ? CoverPixels.wide : CoverPixels.poster) }
            .overlay {
                // 多停点缓入，避免单段渐变在停点处留横带硬边。
                LinearGradient(stops: [.init(color: .clear, location: 0.36),
                                       .init(color: .black.opacity(0.06), location: 0.56),
                                       .init(color: .black.opacity(0.22), location: 0.74),
                                       .init(color: .black.opacity(0.48), location: 0.90),
                                       .init(color: .black.opacity(0.70), location: 1)],
                               startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) { if let rank { PosterRankNumeral(rank: rank) } }
            .overlay(alignment: .topTrailing) {
                if series.isNew {
                    Text("新剧").font(.stv(10.5, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: DS.Radius.xs)).padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showEpisodes, let e = DS.episodes(series) {
                    Text(e).font(.stv(DS.FontSize.caption, weight: .medium)).foregroundStyle(.white.opacity(0.94))
                        .shadow(color: .black.opacity(0.60), radius: 2, y: 1)
                        .lineLimit(1)
                        .padding(.trailing, DS.Space.sm).padding(.bottom, 7)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// Grid / shelf cell: poster + 14 pt title + 12 pt subtitle (`.cell`).
struct PosterCellView: View {
    let series: HGSeries
    var rank: Int? = nil
    var subtitle: String? = nil
    @Environment(\.zoomNS) private var ns
    var body: some View {
        NavigationLink(value: Route.series(series)) {
            VStack(alignment: .leading, spacing: 0) {
                PosterArt(series: series, rank: rank).continuityZoomSource(series.id, in: ns)
                Text(series.title).font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1)
                    .padding(.top, 7)
                let sub = subtitle ?? DS.heat(series)
                if !sub.isEmpty {
                    Text(sub).font(.stv(DS.FontSize.footnote)).foregroundStyle(STVTheme.secondary).lineLimit(1).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: DS.Press.regular))
    }
}

/// Ranked list row from #4 on (`.rrow`): numeral · DS.Poster.thumb poster · title, tags, episodes + heat.
struct RankListRow: View {
    let series: HGSeries
    let rank: Int
    @Environment(\.zoomNS) private var ns
    var body: some View {
        NavigationLink(value: Route.series(series)) {
            HStack(spacing: DS.Space.md) {
                Text("\(rank)").font(.stv(DS.FontSize.title, weight: .heavy)).italic()
                    .foregroundStyle(STVTheme.rankColor(rank)).frame(width: 26)
                    .minimumScaleFactor(0.6).lineLimit(1)
                CoverView(url: series.cover, corner: DS.Radius.sm, maxPixelSize: CoverPixels.thumb).dsPosterFrame(DS.Poster.thumb).continuityZoomSource(series.id, in: ns)
                VStack(alignment: .leading, spacing: 0) {
                    Text(series.title).font(.stv(16, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1)
                    let tags = Array((series.tags + (series.isNew ? ["新剧"] : [])).prefix(3))
                    if !tags.isEmpty {
                        HStack(spacing: 5) { ForEach(tags, id: \.self) { DSTag(text: $0) } }.padding(.top, 6)
                    }
                    HStack(spacing: 5) {
                        if let e = DS.episodes(series) { Text(e) }
                        if series.playCount > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "flame").font(.stv(DS.FontSize.caption, weight: .semibold))
                                Text(DS.count(series.playCount))
                            }
                            .fontWeight(.semibold).foregroundStyle(STVTheme.accentWarm)
                        }
                    }
                    .font(.stv(DS.FontSize.footnote)).foregroundStyle(STVTheme.secondary).padding(.top, 7)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: DS.Press.regular))
    }
}

/// Hairline separator (`+ .row { border-top }`).
struct Hairline: View {
    var body: some View { STVTheme.hairline.frame(height: 1) }
}

// MARK: - Continuity Zoom Transition Helpers (iOS 18+ with iOS 16-17 & Reduce Motion fallback)

private struct ContinuityZoomSourceModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace, !reduceMotion {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

private struct ContinuityZoomDestinationModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace, !reduceMotion {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

extension View {
    /// Marks a poster or actor card as a continuity zoom source on iOS 18+, gracefully falling back on iOS 16–17 and under Reduce Motion.
    func continuityZoomSource(_ id: String, in namespace: Namespace.ID?) -> some View {
        modifier(ContinuityZoomSourceModifier(id: id, namespace: namespace))
    }

    /// Binds a detail destination to its zoom source on iOS 18+, gracefully falling back on iOS 16–17 and under Reduce Motion.
    func continuityZoomDestination(_ id: String, in namespace: Namespace.ID?) -> some View {
        modifier(ContinuityZoomDestinationModifier(id: id, namespace: namespace))
    }
}

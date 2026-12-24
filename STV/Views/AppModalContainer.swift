import SwiftUI

/// 全 App 唯一弹窗容器（收敛批3：DSSheet 已迁移至此，不再有第二种弹窗）。
///
/// 两种形态共用同一表面规格（不透明 `STVTheme.sheet`、圆角 24、限宽 560）：
/// 1. 表单形态 `AppModalContainer(title:cancelTitle:confirmTitle:onCancel:onConfirm:) {}`：
///    固定标题栏（取消/完成）+ 容器内唯一 ScrollView，内容不自带滚动；
/// 2. 列表形态 `AppModalContainer(title, subtitle:onClose:) {}`（原 DSSheet 签名）：
///    标题+副标题+关闭钮，内容自带滚动（List/ScrollView/WebView），可带钉底 footer。
///
/// 共同约定：
/// - 自带不透明表面 + 圆角裁剪 + 细描边，绝不透明穿透到下层背景图；
/// - 尺寸只由调用方 `presentationDetents` 决定（三档 0.64/0.8/large，
///   内容高 sheet 用 height 档），容器不铺 `ignoresSafeArea`；
/// - 标题栏固定在容器顶部，内容再多也不会把「取消 / 完成 / 关闭」滚出屏幕。
struct AppModalContainer<Trailing: View, Content: View, Footer: View>: View {
    var title: String
    /// 列表形态副标题；表单形态恒 nil。
    var subtitle: String? = nil
    /// 列表形态关闭钮的无障碍标识。
    var closeID: String? = nil
    /// 列表形态关闭回调；nil = 直接 dismiss。
    var onClose: (() -> Void)? = nil
    /// 表单形态左按钮；nil = 不显示。
    var cancelTitle: String? = nil
    /// 表单形态右按钮；nil = 不显示。列表形态恒 nil（用关闭钮）。
    var confirmTitle: String? = nil
    var cancelDisabled = false
    var confirmDisabled = false
    var onCancel: () -> Void = {}
    var onConfirm: () -> Void = {}
    /// true = 表单形态（容器内 ScrollView 包内容）；false = 内容自带滚动。
    var scrollsContent = false
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var theme = AppThemeStore.shared
    /// 观察强调色：弹窗内切色（如高亮）时标题栏「完成」等 accent 元素立即跟随，
    /// 不依赖呈现页是否重算。
    @ObservedObject private var accent = AppAccentStore.shared
    /// 弹窗是独立呈现层级，根视图的 environment 更新不保证实时穿透；
    /// 这里直接观察背景店并向下再注入，滑杆就在弹窗里拖，弹窗内卡片必须当场跟随。
    @ObservedObject private var background = AppBackgroundStore.shared
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        VStack(spacing: 0) {
            if scrollsContent { formHeader } else { sheetHeader }
            Rectangle()
                .fill(STVTheme.divider)
                .frame(height: 0.6)
            if scrollsContent {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // 底部留足：最后一项要能完整滑出来点得到。
                        .padding(.bottom, 28)
                }
                // 底部系统雾化带恒藏，弹窗升起时不跟着飘。
                .hideScrollEdgeEffect(true, edges: .bottom)
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                footer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.stvCardOpacity, background.cardOpacity)
        // 主题在弹窗内切换（如外观页选手绘金）时，子视图读到的材质也要当场跟随。
        .environment(\.appVisualTheme, theme.visualTheme)
        // 弹窗是不透明表面：内部控件走平填，不再叠玻璃。
        .onGlassSurface()
        .tint(STVTheme.accent)
        .background(surface)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous))
        .overlay(
            // 手绘金弹窗金色虚线描边，与卡片同一手绘语言；默认实线。
            RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous)
                .strokeBorder(STVTheme.cardBorder,
                              style: DSHandDrawn.rimStyle(gold: theme.visualTheme == .doodleGold,
                                                          lineWidth: 0.8))
        )
        // 限宽：横屏 / 平板弹窗卡片居中、最多 560pt，不铺满整屏宽。
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        // 统一无小白条：所有弹窗都不显示系统 grabber。
        .presentationDragIndicator(.hidden)
        // 外层透明只为了让圆角外面的系统 sheet 底让开；卡片本身是不透明表面，不会透出背景图。
        .compatPresentationBackground(Color.clear)
        // 弹窗配色跟 App 内主题一致，不跟随系统深浅色乱跳。
        .stvSheetColorScheme(theme.appearance.colorScheme ?? systemScheme)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        // 柔和入场：轻微淡入；开启「减弱动态效果」时直接显示。
        .modalEntrance()
    }

    private var surface: Color {
        STVTheme.sheet
    }

    /// 表单形态标题栏：居中标题 + 左取消 / 右完成。
    private var formHeader: some View {
        ZStack {
            Text(title)
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(STVTheme.text)
                .lineLimit(1)
                .padding(.horizontal, 76)

            HStack(spacing: 0) {
                if let cancelTitle {
                    Button {
                        guard !cancelDisabled else { return }
                        onCancel()
                    } label: {
                        Text(cancelTitle)
                            .font(.stv(15))
                            .foregroundStyle(cancelDisabled ? STVTheme.tertiary : STVTheme.secondary)
                            .frame(minWidth: 60, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(cancelDisabled)
                }
                Spacer(minLength: 0)
                // 表单形态右上角附加位（如头像页的恢复默认菜单），在「完成」左侧。
                trailing
                if let confirmTitle {
                    Button {
                        guard !confirmDisabled else { return }
                        onConfirm()
                    } label: {
                        Text(confirmTitle)
                            .font(.stv(15, weight: .semibold))
                            .foregroundStyle(confirmDisabled ? STVTheme.tertiary : STVTheme.accent)
                            .frame(minWidth: 60, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(confirmDisabled)
                }
            }
        }
        .padding(.horizontal, DS.Space.page)
        .frame(height: 52)
        .background(surface)
    }

    /// 列表形态标题栏：左标题（+副标题）、右 trailing + 关闭钮。
    private var sheetHeader: some View {
        HStack(spacing: DS.Space.s10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).dsFont(DS.FontSize.title, .bold, relativeTo: .title3).foregroundStyle(STVTheme.text).lineLimit(1)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("sheet.title")
                if let subtitle { Text(subtitle).dsFont(13, relativeTo: .footnote).foregroundStyle(STVTheme.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
            trailing
            RoundIconButton(systemName: "xmark", size: 36) { if let onClose { onClose() } else { dismiss() } }
                .accessibilityLabel("关闭").accessibilityIdentifier(closeID ?? "sheet.close")
        }
        .padding(.horizontal, DS.Space.page).padding(.top, DS.Space.page).padding(.bottom, DS.Space.sm)
        .background(surface)
    }
}

extension AppModalContainer where Trailing == EmptyView, Footer == EmptyView {
    /// 表单形态（原签名不变）：取消/完成 + 容器内滚动。
    init(title: String, cancelTitle: String? = "取消", confirmTitle: String? = "完成",
         cancelDisabled: Bool = false, confirmDisabled: Bool = false,
         onCancel: @escaping () -> Void = {}, onConfirm: @escaping () -> Void = {},
         @ViewBuilder content: () -> Content) {
        self.init(title: title, cancelTitle: cancelTitle, confirmTitle: confirmTitle,
                  cancelDisabled: cancelDisabled, confirmDisabled: confirmDisabled,
                  onCancel: onCancel, onConfirm: onConfirm, scrollsContent: true,
                  trailing: { EmptyView() }, content: content, footer: { EmptyView() })
    }

    /// 列表形态（原 DSSheet 签名）：标题/副标题/关闭钮，内容自带滚动。
    init(_ title: String, subtitle: String? = nil, closeID: String? = nil,
         onClose: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, closeID: closeID, onClose: onClose,
                  trailing: { EmptyView() }, content: content, footer: { EmptyView() })
    }
}

extension AppModalContainer where Footer == EmptyView {
    /// 表单形态 + 右上角附加位（标题栏「完成」左侧，如菜单钮）。
    init(title: String, cancelTitle: String? = "取消", confirmTitle: String? = "完成",
         cancelDisabled: Bool = false, confirmDisabled: Bool = false,
         onCancel: @escaping () -> Void = {}, onConfirm: @escaping () -> Void = {},
         @ViewBuilder trailing: () -> Trailing,
         @ViewBuilder content: () -> Content) {
        self.init(title: title, cancelTitle: cancelTitle, confirmTitle: confirmTitle,
                  cancelDisabled: cancelDisabled, confirmDisabled: confirmDisabled,
                  onCancel: onCancel, onConfirm: onConfirm, scrollsContent: true,
                  trailing: trailing, content: content, footer: { EmptyView() })
    }
}

extension AppModalContainer where Trailing == EmptyView {
    /// 列表形态 + 钉底 footer（原 DSSheet 签名）。
    init(_ title: String, subtitle: String? = nil, closeID: String? = nil,
         onClose: (() -> Void)? = nil, @ViewBuilder content: () -> Content,
         @ViewBuilder footer: () -> Footer) {
        self.init(title: title, subtitle: subtitle, closeID: closeID, onClose: onClose,
                  trailing: { EmptyView() }, content: content, footer: footer)
    }
}

/// 钉在弹窗底部的操作区（原 DSSheetFooter）。
struct AppModalFooter<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: DS.Space.s10) { content }
            .padding(.horizontal, DS.Space.page).padding(.top, DS.Space.s10).padding(.bottom, DS.Space.md)
    }
}

/// 弹窗里的分组标题（「资料」「徽章」「显示」这种）。
struct AppModalSectionTitle: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.stv(12, weight: .semibold))
            .foregroundStyle(STVTheme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }
}

/// 弹窗里的白色分组卡：把若干行框在一起，和设置页保持同一套圆角/描边，但底色不透明。
struct AppModalGroup<Content: View>: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) { content() }
            .background(STVTheme.card(opacity: cardOpacity), in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .strokeBorder(STVTheme.cardBorder, lineWidth: 0.7)
            )
            .padding(.horizontal, DS.Space.s14)
    }
}


// MARK: - 弹窗入场动画（柔和不闪断）

private struct ModalEntranceModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    func body(content: Content) -> some View {
        content
            // 只淡入：位移/缩放与系统 sheet 升起动画叠加会让卡片相对容器漂移抖动，
            // 也不拿透明度当入场手段的下限（0.86 起步），避免 onAppear 未触发导致弹窗看不见。
            .opacity(entered ? 1 : 0.86)
            .onAppear {
                guard !entered else { return }
                // 兜底：入场状态一定会在极短时间内落定，避免任何情况下停在半透明。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if !entered { entered = true }
                }
                if reduceMotion {
                    entered = true
                } else {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) { entered = true }
                }
            }
    }
}

extension View {
    func modalEntrance() -> some View { modifier(ModalEntranceModifier()) }
}

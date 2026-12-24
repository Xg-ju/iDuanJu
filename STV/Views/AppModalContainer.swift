import SwiftUI

/// 全 App 统一的弹窗容器（Sheet / 自定义浮层都用它）。
///
/// 目的：把所有弹窗收敛成一套「稳定结构」，从根上避免
/// 「点一下内容消失、只剩整屏背景大图」「标题被滚走」「弹窗被撑成全屏」这类问题：
///
/// 1. 固定三层：顶部标题栏（不滚）/ 中间唯一 ScrollView / 底部留白（24pt+，最后一项可完整滑出）；
/// 2. 自带**不透明**表面（`STVTheme.sheet`）+ 圆角裁剪 + 细描边，绝不透明穿透到下层背景图；
/// 3. 尺寸只由 `presentationDetents` 决定，容器自身不铺 `ignoresSafeArea`、不用无约束 GeometryReader；
/// 4. 标题栏固定在容器顶部，内容再多也不会把「取消 / 完成」滚出屏幕。
///
/// 用法：
/// ```swift
/// AppModalContainer(title: "头像", confirmDisabled: !hasChanges,
///                   onCancel: { dismiss() }, onConfirm: { commit() }) {
///     ...内容...
/// }
/// .presentationDetents([.height(h)])
/// ```
struct AppModalContainer<Content: View>: View {
    var title: String
    /// nil = 不显示左侧按钮。
    var cancelTitle: String? = "取消"
    /// nil = 不显示右侧按钮（纯展示型弹窗）。
    var confirmTitle: String? = "完成"
    var cancelDisabled = false
    var confirmDisabled = false
    var onCancel: () -> Void = {}
    var onConfirm: () -> Void = {}
    @ViewBuilder var content: () -> Content

    @ObservedObject private var theme = AppThemeStore.shared
    /// 观察强调色：弹窗内切色（如自定义高亮）时标题栏「完成」等 accent 元素立即跟随，
    /// 不依赖呈现页是否重算。
    @ObservedObject private var accent = AppAccentStore.shared
    /// 弹窗是独立呈现层级，根视图的 environment 更新不保证实时穿透；
    /// 这里直接观察背景店并向下再注入，滑杆就在弹窗里拖，弹窗内卡片必须当场跟随。
    @ObservedObject private var background = AppBackgroundStore.shared
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(STVTheme.divider)
                .frame(height: 0.6)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 底部留足：最后一项（「更多局部字体设置」「保存 / 删除」）要能完整滑出来点得到。
                    .padding(.bottom, 28)
            }
            // 与 DSSheet 同口径：底部系统雾化带恒藏，弹窗升起时不跟着飘。
            .hideScrollEdgeEffect(true, edges: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.stvCardOpacity, background.cardOpacity)
        // 主题在弹窗内切换（如自定义外观选手绘金）时，子视图读到的材质也要当场跟随。
        .environment(\.appVisualTheme, theme.visualTheme)
        .background(surface)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous)
                .strokeBorder(STVTheme.cardBorder, lineWidth: 0.8)
        )
        // 限宽：横屏 / 平板弹窗卡片居中、最多 560pt，不铺满整屏宽。
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        // 统一无小白条：所有走本容器的弹窗都不显示系统 grabber。
        .presentationDragIndicator(.hidden)
        // 外层透明只为了让圆角外面的系统 sheet 底让开；卡片本身是不透明表面，不会透出背景图。
        .compatPresentationBackground(Color.clear)
        // 弹窗配色跟 App 内主题一致，不跟随系统深浅色乱跳。
        .stvSheetColorScheme(theme.appearance.colorScheme ?? systemScheme)
        // 柔和入场：底部卡片轻位移 + 淡入，柔和弹簧；开启「减弱动态效果」时直接显示。
        .modalEntrance()
    }

    private var surface: Color {
        STVTheme.sheet
    }

    private var header: some View {
        ZStack {
            Text(title)
                .font(.stv(16, weight: .semibold))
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
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(surface)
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
            .background(STVTheme.card(opacity: cardOpacity), in: RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous)
                    .strokeBorder(STVTheme.cardBorder, lineWidth: 0.7)
            )
            .padding(.horizontal, 14)
    }
}


// MARK: - 弹窗入场动画（柔和不闪断）

private struct ModalEntranceModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    func body(content: Content) -> some View {
        content
            // 只做位移 + 轻微缩放：不拿透明度当入场手段，避免极少数情况下 onAppear 未触发导致弹窗看不见。
            // 只淡入：位移/缩放与系统 sheet 升起动画叠加会让卡片相对容器漂移抖动。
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
                    // response 0.36 / damping 0.86：轻位移 + 淡入，不弹跳过头。
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) { entered = true }
                }
            }
    }
}

extension View {
    func modalEntrance() -> some View { modifier(ModalEntranceModifier()) }
}

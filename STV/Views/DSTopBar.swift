import SwiftUI

/// 全站统一一行顶栏：源切换（leading）+ 分类横滑（center，占满剩余宽）+ 搜索/动作图标（trailing），
/// 恒一行、恒高 `DS.Metric.menuHeight`、左右恒 `DS.Space.page` 页边距，
/// 顶距默认 `DS.Space.pageTop`（「我的」页上边距 8）。
/// 首页频道胶囊、搜索页、发现（模式）页、切换平台弹窗顶部都走这一件，
/// 不再各页拼两行（标题行 + 分类行 / 搜索行 + chips 行）。
/// center 里的横向滚动容器自带内容 inset 时把 `horizontalPadding` 传 0，
/// 避免与滚动内容边距叠加（横向滚动容器不吃页面边距 token）。
struct DSTopBar<Leading: View, Center: View, Trailing: View>: View {
    var horizontalPadding: CGFloat = DS.Space.page
    var verticalPadding: CGFloat = DS.Space.pageTop
    @ViewBuilder var leading: Leading
    @ViewBuilder var center: Center
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.sm) {
            leading
            center
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .frame(minHeight: DS.Metric.menuHeight)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
    }
}

extension DSTopBar where Leading == EmptyView {
    init(horizontalPadding: CGFloat = DS.Space.page,
         verticalPadding: CGFloat = DS.Space.pageTop,
         @ViewBuilder center: () -> Center,
         @ViewBuilder trailing: () -> Trailing) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.leading = EmptyView()
        self.center = center()
        self.trailing = trailing()
    }
}

extension DSTopBar where Trailing == EmptyView {
    init(horizontalPadding: CGFloat = DS.Space.page,
         verticalPadding: CGFloat = DS.Space.pageTop,
         @ViewBuilder leading: () -> Leading,
         @ViewBuilder center: () -> Center) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.leading = leading()
        self.center = center()
        self.trailing = EmptyView()
    }
}

extension DSTopBar where Leading == EmptyView, Trailing == EmptyView {
    init(horizontalPadding: CGFloat = DS.Space.page,
         verticalPadding: CGFloat = DS.Space.pageTop,
         @ViewBuilder center: () -> Center) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.leading = EmptyView()
        self.center = center()
        self.trailing = EmptyView()
    }
}

/// 顶栏圆形图标按钮（搜索 / 登录 / 频道等）：与胶囊同高 40，玻璃面，
/// 各页顶栏 trailing 统一用它，不再手写 frame+background。
struct DSTopBarIconButton: View {
    let systemName: String
    var tint: Color = STVTheme.text
    var accessibilityLabel: String
    var accessibilityID: String? = nil
    var action: () -> Void

    var body: some View {
        Button {
            DS.tick()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: DS.Metric.menuHeight, height: DS.Metric.menuHeight)
                .contentShape(Circle())
                .ymControlSurface(Circle(), floating: true)
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(accessibilityID ?? "")
    }
}

/// 顶栏胶囊搜索框（图标 + 输入 + 清除）：搜索页 / 发现页 / 切换平台弹窗共用，
/// 高度恒 `DS.Metric.menuHeight`，聚焦时强调色描边。
struct DSTopBarSearchField: View {
    let placeholder: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding? = nil
    var accessibilityID: String? = nil
    var onSubmit: () -> Void = {}
    var onClear: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: DS.Space.sm) {
            Image(systemName: "magnifyingglass")
                .font(.stv(15, weight: .medium))
                .foregroundStyle(STVTheme.secondary)
                .accessibilityHidden(true)
            field
            if !text.isEmpty {
                Button {
                    text = ""
                    DS.tick()
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.stv(16))
                        .foregroundStyle(STVTheme.tertiary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
                .transition(DS.transition(.scale(scale: 0.6).combined(with: .opacity), reduce: reduceMotion))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, DS.Space.sm)
        .frame(height: DS.Metric.menuHeight)
        .searchBarWidth()
        .ymControlSurface(Capsule(style: .continuous), floating: true)
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder((focused?.wrappedValue ?? false) ? STVTheme.accent.opacity(0.65) : Color.clear, lineWidth: 1.5)
        }
        .animation(DS.motion(DS.select, reduce: reduceMotion), value: focused?.wrappedValue ?? false)
    }

    @ViewBuilder
    private var field: some View {
        let base = TextField(placeholder, text: $text,
                             prompt: Text(placeholder).foregroundColor(STVTheme.tertiary))
            .submitLabel(.search)
            .onSubmit(onSubmit)
            .font(.stv(16))
            .foregroundStyle(STVTheme.text)
            .tint(STVTheme.accent)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier(accessibilityID ?? "")
        if let focused {
            base.focused(focused)
        } else {
            base
        }
    }
}

extension View {
    /// 统一页面边距（「我的」页实际值）：左右 `DS.Space.page` 16、
    /// 上 `pageTop` 8、下 `pageBottom` 24，按边取 token 不是四边同值。
    /// 只给页面级内容容器用；横向滚动容器不套（其内容 inset 独立）。
    @ViewBuilder
    func dsPagePadding(edges: Edge.Set = .all) -> some View {
        self
            .padding(.leading, edges.contains(.leading) ? DS.Space.pageLeading : 0)
            .padding(.trailing, edges.contains(.trailing) ? DS.Space.pageTrailing : 0)
            .padding(.top, edges.contains(.top) ? DS.Space.pageTop : 0)
            .padding(.bottom, edges.contains(.bottom) ? DS.Space.pageBottom : 0)
    }
}

import SwiftUI
import UIKit

// Form controls and settings lists of the design system. They replace the stock Toggle / Slider / TextField / Picker /
// Form looks, and keep the system accessibility semantics (VoiceOver and UI tests still see switches, sliders, fields).

// MARK: - Switch

/// Toggle style of the app: `Toggle("…", isOn: …).toggleStyle(DSSwitch())`. The whole row is the hit area.
struct DSSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            DS.tick()
            withAnimation(DS.select) { configuration.isOn.toggle() }
        } label: {
            HStack(spacing: DS.Space.md) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                DSSwitchGlyph(isOn: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(DSSwitchPress())
        // VoiceOver / UI tests get a real switch; the explicit style keeps this representation from styling itself.
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(SwitchToggleStyle()) }
    }
}

/// Switch without a label, for rows that lay out their own text.
struct DSSwitchControl: View {
    @Binding var isOn: Bool
    let label: String
    var body: some View {
        Button {
            DS.tick()
            withAnimation(DS.select) { isOn.toggle() }
        } label: { DSSwitchGlyph(isOn: isOn).contentShape(Capsule().inset(by: -8)) }
            .buttonStyle(DSSwitchPress())
            .accessibilityRepresentation { Toggle(label, isOn: $isOn).toggleStyle(SwitchToggleStyle()) }
    }
}

private struct SwitchPressedKey: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
    var switchPressed: Bool {
        get { self[SwitchPressedKey.self] }
        set { self[SwitchPressedKey.self] = newValue }
    }
}

private struct DSSwitchPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.switchPressed, configuration.isPressed)
            .animation(DS.press, value: configuration.isPressed)
    }
}

private struct DSSwitchGlyph: View {
    let isOn: Bool
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.switchPressed) private var pressed
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    var body: some View {
        Capsule()
            .fill(isOn ? STVTheme.accent : STVTheme.glassBorder)
            .overlay { Capsule().strokeBorder(isOn ? .clear : STVTheme.hairline,
                                              style: DSHandDrawn.rimStyle(gold: visualTheme == .doodleGold && !isOn,
                                                                          lineWidth: 1, dash: [4.5, 3.5])) }
            .frame(width: 54, height: 30)
            .overlay(alignment: .leading) {
                if differentiate && isOn { Capsule().fill(.white.opacity(0.9)).frame(width: 2, height: 10).padding(.leading, 11) }
            }
            .overlay(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(Color.white.shadow(.drop(color: .black.opacity(0.18), radius: 2.5, y: 1)))
                    .frame(width: pressed ? 34 : 30, height: 24)
                    .padding(3)
            }
            .opacity(enabled ? 1 : 0.4)
    }
}

// MARK: - Slider

/// Capsule slider: touch anywhere on the track, the thumb turns to clear glass while it is dragged.
/// 实时性约定（与 ThrottledSlider / 小说 PillSlider 一致）：
/// - `commitInterval <= 0`：拖动逐帧提交绑定（本地状态/轻量预览用，零延迟）；
/// - `commitInterval > 0`：前沿 + 尾随节流提交——间隔内未提交的最新草稿会在
///   间隔到期时自动补提交，手指停住不动预览也不会冻结在旧值（旧实现只有前沿，
///   拖快后停住要等松手才生效，就是「预览延迟」的主因之一）；
/// - `onDraft` 每帧回调草稿值（松手后回调 nil），供调用方实时驱动预览/数值标签，
///   重计算仍走节流提交，互不阻塞。
struct DSSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step: Double? = nil
    var tint: Color = STVTheme.accent
    var track: Color = STVTheme.glassBorder
    /// Spoken value; percentages by default.
    var valueLabel: ((Double) -> String)? = nil
    var onEditing: (Bool) -> Void = { _ in }
    /// 草稿节流：拖动中滑块跟草稿，绑定按此间隔提交、松手提交终值。<=0 逐帧提交。
    var commitInterval: TimeInterval = 0.12
    /// 草稿实时回调：拖动中每帧给最新草稿，松手提交终值后给 nil。
    var onDraft: ((Double?) -> Void)? = nil
    @State private var dragging = false
    @State private var draft: Double?
    @State private var lastCommit: Date?
    @State private var trailingWork: DispatchWorkItem?
    @Environment(\.isEnabled) private var enabled

    private var span: Double { max(range.upperBound - range.lowerBound, .ulpOfOne) }
    private var shownValue: Double { draft ?? value }
    private var fraction: Double { min(max((shownValue - range.lowerBound) / span, 0), 1) }

    var body: some View {
        GeometryReader { g in
            let thumb: CGFloat = 30, room = max(g.size.width - thumb, 1), x = room * fraction
            ZStack(alignment: .leading) {
                Capsule().fill(track).frame(height: 6)
                Capsule().fill(tint).frame(width: x + thumb / 2, height: 6)
                thumbView
                    .frame(width: thumb, height: 22)
                    .scaleEffect(dragging ? 1.28 : 1)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !dragging { withAnimation(DS.press) { dragging = true }; lastCommit = nil; onEditing(true) }
                    applyDraft(range.lowerBound + span * min(max((v.location.x - thumb / 2) / room, 0), 1))
                }
                .onEnded { _ in
                    withAnimation(DS.press) { dragging = false }
                    trailingWork?.cancel(); trailingWork = nil
                    if let draft { apply(draft) }
                    draft = nil
                    lastCommit = nil
                    onDraft?(nil)
                    onEditing(false)
                })
        }
        .frame(height: 36)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityElement()
        .accessibilityValue(valueLabel?(shownValue) ?? "\(Int((fraction * 100).rounded()))%")
        .accessibilityAdjustableAction { d in
            let delta = step ?? span / 20
            onEditing(true); apply(min(max(value + (d == .increment ? delta : -delta), range.lowerBound), range.upperBound)); onEditing(false)
        }
        .onDisappear { finishDisappearing() }
    }

    /// 拖动中途视图消失（sheet 被关/切页）：尾随提交不能再等，最新草稿
    /// 立即提交（拖动中已多次提交，终值本就该生效），并把草稿/编辑态
    /// 通知清掉，调用方不会卡在预览态。
    private func finishDisappearing() {
        trailingWork?.cancel(); trailingWork = nil
        guard dragging || draft != nil else { return }
        dragging = false
        if let draft { apply(draft) }
        draft = nil
        lastCommit = nil
        onDraft?(nil)
        onEditing(false)
    }

    @ViewBuilder private var thumbView: some View {
        if #available(iOS 26.0, *), dragging {
            Color.clear.liquidGlassCapsule(tone: .clear, interactive: true)
        } else {
            Capsule().fill(Color.white.shadow(.drop(color: .black.opacity(0.22), radius: 3, y: 1)))
        }
    }

    private func applyDraft(_ raw: Double) {
        let v = min(max(step.map { (raw / $0).rounded() * $0 } ?? raw,
                        range.lowerBound), range.upperBound)
        draft = v
        onDraft?(v)
        let now = Date()
        if commitInterval <= 0 || (lastCommit.map({ now.timeIntervalSince($0) >= commitInterval }) ?? true) {
            trailingWork?.cancel(); trailingWork = nil
            lastCommit = now
            if v != value { value = v }
        } else if let lastCommit {
            // 尾随补提交：到期时刻固定为 lastCommit+interval（不随后续拖动顺延），
            // 只保留最新草稿；手指停住也能在 ≤interval 内看到终值生效。
            trailingWork?.cancel()
            let binding = $value
            let work = DispatchWorkItem {
                if binding.wrappedValue != v { binding.wrappedValue = v }
            }
            trailingWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + max(0, commitInterval - now.timeIntervalSince(lastCommit)),
                execute: work)
        }
    }

    private func apply(_ raw: Double) {
        let v = step.map { (raw / $0).rounded() * $0 } ?? raw
        if v != value { value = min(max(v, range.lowerBound), range.upperBound) }
    }
}

/// 系统 Slider 的草稿节流版：拖动中只更新本地草稿（滑块跟手），按
/// `commitInterval` 节流提交到绑定，松手提交终值。绑定背后是全局 store /
/// 落盘 / 音频参数时，逐帧提交会整树重排 + 反复写盘，就是「滑块顿」。
/// 实时性约定同 DSSlider：`commitInterval <= 0` 逐帧提交；>0 前沿+尾随节流
/// （停住不动也补提交，不冻结）；`onDraft` 每帧给草稿供预览/标签实时跟随。
/// `releaseOnly` 用于提交有破坏性副作用（裁剪已佩戴徽章）或 seek 的场景：
/// 拖动中完全不提交、松手一次应用，但 `onDraft` 仍实时，数值/时间标签不冻结。
/// 辅助功能步进无拖动过程，值变即提交。
struct ThrottledSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double? = nil
    var commitInterval: TimeInterval = 0.12
    var releaseOnly: Bool = false
    var onDraft: ((Double?) -> Void)? = nil

    @State private var draft: Double?
    @State private var editing = false
    @State private var lastCommit: Date?
    @State private var trailingWork: DispatchWorkItem?

    var body: some View {
        Group {
            if let step {
                Slider(value: draftBinding, in: range, step: step, onEditingChanged: editingChanged)
            } else {
                Slider(value: draftBinding, in: range, onEditingChanged: editingChanged)
            }
        }
        .onDisappear { finishDisappearing() }
    }

    /// 消失语义：普通节流滑杆提交最新草稿；releaseOnly 的草稿带破坏性
    /// 副作用（seek/裁剪），没松手就消失等于放弃，不应用。两种都清草稿
    /// 并回调 onDraft(nil)，预览态不残留。
    private func finishDisappearing() {
        trailingWork?.cancel(); trailingWork = nil
        guard editing || draft != nil else { return }
        editing = false
        if !releaseOnly, let draft { commit(draft) }
        draft = nil
        lastCommit = nil
        onDraft?(nil)
    }

    private var draftBinding: Binding<Double> {
        Binding(
            get: { draft ?? value },
            set: { next in
                draft = next
                onDraft?(next)
                if !editing {
                    commit(next) // 辅助功能/键盘步进：没有松手事件，立即应用
                    onDraft?(nil)
                } else if !releaseOnly {
                    let now = Date()
                    if commitInterval <= 0
                        || (lastCommit.map({ now.timeIntervalSince($0) >= commitInterval }) ?? true) {
                        trailingWork?.cancel(); trailingWork = nil
                        commit(next)
                        lastCommit = now
                    } else if let lastCommit {
                        trailingWork?.cancel()
                        let binding = $value
                        let work = DispatchWorkItem {
                            if binding.wrappedValue != next { binding.wrappedValue = next }
                        }
                        trailingWork = work
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + max(0, commitInterval - now.timeIntervalSince(lastCommit)),
                            execute: work)
                    }
                }
            }
        )
    }

    private func editingChanged(_ isEditing: Bool) {
        editing = isEditing
        if isEditing {
            lastCommit = nil
        } else {
            trailingWork?.cancel(); trailingWork = nil
            if let draft { commit(draft) }
            draft = nil
            lastCommit = nil
            onDraft?(nil)
        }
    }

    private func commit(_ next: Double) {
        if value != next { value = next }
    }
}

// MARK: - Search bar width

extension View {
    /// 全站搜索栏限宽：iPad 上不再拉满整行，最宽约 560pt 并按现有布局左对齐
    /// （调用方在 HStack 里加 Spacer 即可把尾部按钮仍推到右缘）。
    /// layoutPriority 保证与 Spacer 同行时先满足搜索栏（至 560），
    /// iPhone 窄屏则占满剩余宽、不被 Spacer 挤小。560 以下宽度为 no-op。
    func searchBarWidth() -> some View {
        frame(maxWidth: 560, alignment: .leading)
            .layoutPriority(1)
    }
}

// MARK: - Text field

/// Rounded field with optional icon, secure entry and a clear button. `id` is the text field's accessibility identifier.
struct DSTextField: View {
    let placeholder: String
    @Binding var text: String
    var icon: String? = nil
    var secure = false
    var mono = false
    var clearable = true
    var id: String? = nil
    @FocusState private var focused: Bool
    @State private var reveal = false
    @Environment(\.appVisualTheme) private var visualTheme

    init(_ placeholder: String, text: Binding<String>, icon: String? = nil, secure: Bool = false, mono: Bool = false, clearable: Bool = true, id: String? = nil) {
        self.placeholder = placeholder
        _text = text
        self.icon = icon
        self.secure = secure
        self.mono = mono
        self.clearable = clearable
        self.id = id
    }

    var body: some View {
        HStack(spacing: DS.Space.s10) {
            if let icon { Image(systemName: icon).font(.stv(DS.FontSize.body, weight: .medium)).foregroundStyle(STVTheme.tertiary).accessibilityHidden(true) }
            field
                .font(mono ? .stv(DS.FontSize.body, design: .monospaced) : .stv(DS.FontSize.headline))
                .foregroundStyle(STVTheme.text).tint(STVTheme.accent)
                .focused($focused)
                .modifier(OptionalID(id: id))
            if secure {
                Button { reveal.toggle() } label: {
                    Image(systemName: reveal ? "eye.slash" : "eye").font(.stv(14, weight: .medium)).foregroundStyle(STVTheme.tertiary)
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(reveal ? "隐藏" : "显示")
            } else if clearable && focused && !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.stv(DS.FontSize.body)).foregroundStyle(STVTheme.tertiary)
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("清除")
            }
        }
        .padding(.leading, DS.Space.s14).padding(.trailing, DS.Space.sm)
        .frame(minHeight: 46)
        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous).strokeBorder(focused ? STVTheme.accentLine : STVTheme.glassBorder, style: DSHandDrawn.rimStyle(gold: visualTheme == .doodleGold && !focused, lineWidth: 1)) }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .animation(.easeOut(duration: 0.15), value: focused)
        // 放大镜图标即搜索框（搜插件/片源/书源…）：限宽；登录/URL 等表单字段不设限。
        .modifier(SearchBarCap(enabled: icon == "magnifyingglass"))
    }

    private struct SearchBarCap: ViewModifier {
        let enabled: Bool
        @ViewBuilder
        func body(content: Content) -> some View {
            if enabled { content.searchBarWidth() } else { content }
        }
    }

    @ViewBuilder private var field: some View {
        let prompt = Text(placeholder).foregroundColor(STVTheme.tertiary)
        if secure && !reveal { SecureField(placeholder, text: $text, prompt: prompt) }
        else { TextField(placeholder, text: $text, prompt: prompt) }
    }

    private struct OptionalID: ViewModifier {
        let id: String?
        func body(content: Content) -> some View { if let id { content.accessibilityIdentifier(id) } else { content } }
    }
}

// MARK: - Settings list

/// Titled card of rows with hairline separators between them (replaces Form / List sections).
struct DSSection<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    var separatorInset: CGFloat = 16
    @ViewBuilder var content: Content

    init(_ title: String? = nil, footer: String? = nil, separatorInset: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.separatorInset = separatorInset
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            if let title {
                // 分区标题纯文字、与卡片左缘对齐（页边距只 16）。
                Text(title).dsFont(13, .semibold, relativeTo: .footnote).foregroundStyle(STVTheme.secondary)
                    .padding(.horizontal, DS.Space.page).accessibilityAddTraits(.isHeader)
            }
            _VariadicView.Tree(DSRowStack(inset: separatorInset)) { content }
                // Press highlights follow the card's corners.
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
                .padding(.horizontal, DS.Space.page)
            if let footer {
                Text(footer).dsFont(DS.FontSize.footnote, relativeTo: .caption).foregroundStyle(STVTheme.tertiary).lineSpacing(3)
                    .padding(.horizontal, DS.Space.page)
            }
        }
    }
}

private struct DSRowStack: _VariadicView_UnaryViewRoot {
    let inset: CGFloat
    @ViewBuilder func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        VStack(spacing: 0) {
            ForEach(children) { child in
                child
                if child.id != last { Hairline().padding(.leading, inset) }
            }
        }
    }
}

/// Icon + title + optional subtitle / value: the content of one settings row.
struct DSRowLabel: View {
    let title: String
    var icon: String? = nil
    var subtitle: String? = nil
    var value: String? = nil
    var tint: Color = STVTheme.text
    /// 设置行图标中性灰底（强调色预算，收敛批3）；破坏性行显式传 danger。
    var iconTint: Color = STVTheme.secondary
    var iconGround: Color = STVTheme.glass
    var chevron = false
    var body: some View {
        HStack(spacing: DS.Space.md) {
            if let icon { IconWell(systemName: icon, size: 32, corner: DS.Radius.md, tint: iconTint, ground: iconGround) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).dsFont(15, .medium, role: .body).foregroundStyle(tint).multilineTextAlignment(.leading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).dsFont(DS.FontSize.footnote, relativeTo: .caption, role: .body).foregroundStyle(STVTheme.secondary).multilineTextAlignment(.leading).lineSpacing(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let value, !value.isEmpty {
                Text(value).dsFont(14, relativeTo: .subheadline, role: .body).foregroundStyle(STVTheme.secondary).lineLimit(1)
            }
            if chevron { Image(systemName: "chevron.right").font(.stv(DS.FontSize.footnote, weight: .semibold)).foregroundStyle(STVTheme.tertiary).accessibilityHidden(true) }
        }
    }
}

/// Paddings + minimum height of one row.
struct DSRowInset: ViewModifier {
    var vertical: CGFloat = 10
    func body(content: Content) -> some View {
        content.padding(.horizontal, DS.Space.page).padding(.vertical, vertical).frame(minHeight: 52).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

extension View {
    /// Any custom content laid out as a settings row.
    func dsRow(vertical: CGFloat = 10) -> some View { modifier(DSRowInset(vertical: vertical)) }
}

/// Press highlight for rows inside a card.
struct DSRowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? STVTheme.glass : .clear)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// One row: a plain label, an action, or a custom trailing accessory.
struct DSRow<Accessory: View>: View {
    let title: String
    var icon: String? = nil
    var subtitle: String? = nil
    var value: String? = nil
    var role: ButtonRole? = nil
    var chevron = false
    var action: (() -> Void)? = nil
    let accessory: Accessory
    @Environment(\.isEnabled) private var enabled

    init(title: String, icon: String? = nil, subtitle: String? = nil, value: String? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.icon = icon
        self.subtitle = subtitle
        self.value = value
        self.accessory = accessory()
    }

    private var destructive: Bool { role == .destructive }

    var body: some View {
        if let action {
            Button(role: role, action: action) { row }.buttonStyle(DSRowPress()).opacity(enabled ? 1 : 0.4)
        } else { row }
    }

    private var row: some View {
        HStack(spacing: DS.Space.s10) {
            DSRowLabel(title: title, icon: icon, subtitle: subtitle, value: value, tint: destructive ? DSTone.danger : STVTheme.text,
                       iconTint: destructive ? DSTone.danger : STVTheme.secondary, iconGround: destructive ? DSTone.dangerSoft : STVTheme.glass, chevron: chevron)
            accessory
        }
        .dsRow()
    }
}

extension DSRow where Accessory == EmptyView {
    init(_ title: String, icon: String? = nil, subtitle: String? = nil, value: String? = nil, role: ButtonRole? = nil, chevron: Bool = false, action: (() -> Void)? = nil) {
        self.init(title: title, icon: icon, subtitle: subtitle, value: value) { EmptyView() }
        self.role = role
        self.chevron = chevron
        self.action = action
    }
}

/// Row that pushes a route.
struct DSLinkRow<V: Hashable>: View {
    let title: String
    let route: V
    var icon: String? = nil
    var subtitle: String? = nil
    var value: String? = nil
    init(_ title: String, route: V, icon: String? = nil, subtitle: String? = nil, value: String? = nil) {
        self.title = title
        self.route = route
        self.icon = icon
        self.subtitle = subtitle
        self.value = value
    }
    var body: some View {
        NavigationLink(value: route) {
            DSRowLabel(title: title, icon: icon, subtitle: subtitle, value: value, chevron: true).dsRow()
        }
        .buttonStyle(DSRowPress())
    }
}

/// Row with a switch.
struct DSToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var icon: String? = nil
    var subtitle: String? = nil
    init(_ title: String, isOn: Binding<Bool>, icon: String? = nil, subtitle: String? = nil) {
        self.title = title
        _isOn = isOn
        self.icon = icon
        self.subtitle = subtitle
    }
    var body: some View {
        Toggle(isOn: $isOn) { DSRowLabel(title: title, icon: icon, subtitle: subtitle) }
            .toggleStyle(DSSwitch())
            .dsRow()
    }
}

/// Semantic colours that are not brand colours.
enum DSTone {
    static let danger = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.42, blue: 0.40, alpha: 1) : UIColor(red: 0.86, green: 0.20, blue: 0.18, alpha: 1) })
    static let dangerSoft = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.42, blue: 0.40, alpha: 0.16) : UIColor(red: 0.86, green: 0.20, blue: 0.18, alpha: 0.10) })
}

// MARK: - Picker

/// One choice out of a few: segmented (2–4 short options), a capsule with a system menu (compact places), or a row that
/// opens an option sheet (long lists).
struct DSPicker<T: Hashable>: View {
    enum Style { case segmented, menu, row }
    let title: String
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String
    var style: Style = .segmented
    var icon: String? = nil
    var subtitle: String? = nil
    @State private var open = false

    init(_ title: String, options: [T], selection: Binding<T>, style: Style = .segmented, icon: String? = nil, subtitle: String? = nil, label: @escaping (T) -> String) {
        self.title = title
        self.options = options
        _selection = selection
        self.style = style
        self.icon = icon
        self.subtitle = subtitle
        self.label = label
    }

    var body: some View {
        switch style {
        case .segmented:
            SegmentedTabs(items: options, selection: $selection, label: label, idPrefix: "picker.\(title)")
                .accessibilityElement(children: .contain).accessibilityLabel(title)
        case .menu:
            Menu {
                ForEach(options, id: \.self) { o in
                    Button { selection = o } label: {
                        if o == selection { Label(label(o), systemImage: "checkmark") } else { Text(label(o)) }
                    }
                }
            } label: { CapsuleLabel(title: label(selection), icon: icon, trailingIcon: "chevron.up.chevron.down") }
                .accessibilityLabel(title).accessibilityValue(label(selection))
        case .row:
            Button { open = true } label: {
                DSRowLabel(title: title, icon: icon, subtitle: subtitle, value: label(selection), chevron: true).dsRow()
            }
            .buttonStyle(DSRowPress())
            .dsOptions(isPresented: $open, title: title, options: options, selection: $selection, label: label)
        }
    }
}

// MARK: - Search field

/// Capsule search field with a trailing action. `floating`: in a header over scrolling content (glass capsule).
struct SearchField: View {
    @Binding var text: String
    var placeholder = "搜索短剧 / 演员"
    var floating = false
    var id: String? = nil
    var onSubmit: () -> Void
    var onCancel: (() -> Void)?
    @FocusState private var focused: Bool
    @Environment(\.onGlass) private var onGlass
    var body: some View {
        HStack(spacing: DS.Space.s10) {
            HStack(spacing: DS.Space.sm) {
                Image(systemName: "magnifyingglass").font(.stv(DS.FontSize.body, weight: .medium)).foregroundStyle(STVTheme.secondary).accessibilityHidden(true)
                TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundColor(STVTheme.tertiary))
                    .focused($focused).submitLabel(.search).onSubmit(onSubmit)
                    .font(.stv(15)).foregroundStyle(STVTheme.text).tint(STVTheme.accent)
                    .accessibilityIdentifier(id ?? "search.input")
                if !text.isEmpty {
                    Button { text = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").font(.stv(15)).foregroundStyle(STVTheme.tertiary)
                            .frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("清除")
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .padding(.leading, DS.Space.s14).padding(.trailing, 6).frame(height: 44)
            .modifier(SearchGround(glass: floating && !onGlass))
            .animation(DS.press, value: text.isEmpty)
            if let onCancel {
                Button(action: onCancel) { Text("取消").font(.stv(DS.FontSize.body, weight: .medium)).foregroundStyle(STVTheme.text).frame(minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(PressScale())
            } else {
                Button(action: onSubmit) { Text("搜索").font(.stv(DS.FontSize.body, weight: .semibold)).foregroundStyle(STVTheme.accent).frame(minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(PressScale())
            }
        }
        .searchBarWidth()
    }

    private struct SearchGround: ViewModifier {
        let glass: Bool
        @Environment(\.appVisualTheme) private var visualTheme
        @ViewBuilder
        func body(content: Content) -> some View {
            if glass {
                content.ymControlSurface(Capsule(style: .continuous), floating: true)
            } else {
                content
                    .background(STVTheme.glass, in: Capsule())
                    .overlay(Capsule().strokeBorder(STVTheme.glassBorder,
                                                    style: DSHandDrawn.rimStyle(gold: visualTheme == .doodleGold,
                                                                                lineWidth: 0.8, dash: [5, 3.5])))
            }
        }
    }
}

/// Multi-line editor in the same shape as `DSTextField`.
struct DSTextEditor: View {
    let placeholder: String
    @Binding var text: String
    var mono = false
    @FocusState private var focused: Bool
    @Environment(\.appVisualTheme) private var visualTheme
    var body: some View {
        TextEditor(text: $text)
            .scrollContentBackground(.hidden)
            .font(mono ? .system(.footnote, design: .monospaced) : .body)
            .foregroundStyle(STVTheme.text).tint(STVTheme.accent)
            .focused($focused)
            .padding(.horizontal, 10).padding(.vertical, DS.Space.sm)
            .overlay(alignment: .topLeading) {
                if text.isEmpty { Text(placeholder).font(.stv(13)).foregroundStyle(STVTheme.tertiary).padding(.horizontal, 15).padding(.vertical, 16).allowsHitTesting(false) }
            }
            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous).strokeBorder(focused ? STVTheme.accentLine : STVTheme.glassBorder, style: DSHandDrawn.rimStyle(gold: visualTheme == .doodleGold && !focused, lineWidth: 1)) }
    }
}

/// 正序 / 倒序 switch used by chapter and episode lists.
struct DSOrderToggle: View {
    @Binding var ascending: Bool
    var id: String? = nil
    var body: some View {
        Button { DS.tick(); withAnimation(DS.select) { ascending.toggle() } } label: {
            HStack(spacing: 4) {
                Image(systemName: ascending ? "arrow.up" : "arrow.down").font(.stv(DS.FontSize.caption, weight: .bold)).compatSymbolReplace()
                Text(ascending ? "正序" : "倒序").font(.stv(13, weight: .medium))
            }
            .foregroundStyle(STVTheme.secondary)
            .contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("排序").accessibilityValue(ascending ? "正序" : "倒序")
        .accessibilityIdentifier(id ?? "order.toggle")
    }
}

// MARK: - DSFormPage（收敛批4：AI 四页删原生 Form 的统一容器）

/// 二级表单页容器：DSNavBar 顶栏（关闭钮 + 可选右侧动作）+ 滚动内容，
/// 内容用 DSSection / DSRow / DSToggleRow / DSPicker / DSTextField 拼。
/// 全站不再出现原生 Form/List 皮肤。
struct DSFormPage<Content: View, Trailing: View>: View {
    let title: String
    var onClose: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            DSNavBar(title: title, leading: {
                if let onClose {
                    DSBarButton(systemName: "xmark") { onClose() }
                        .accessibilityLabel("关闭")
                }
            }, trailing: trailing)
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.s18) {
                    content()
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, DS.Space.page)
                .padding(.top, DS.Space.s14)
                .padding(.bottom, DS.Space.pageBottom)
            }
            .scrollIndicators(.hidden)
            .compatScrollContent()
        }
        .background(STVTheme.bgSolid)
    }
}

extension DSFormPage where Trailing == EmptyView {
    init(title: String, onClose: (() -> Void)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.onClose = onClose
        self.trailing = { EmptyView() }
        self.content = content
    }
}

/// 表单主动作行：整宽主按钮，busy 时带转圈并禁用。
struct DSActionRow: View {
    let title: String
    var busy = false
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button {
            DS.tick()
            action()
        } label: {
            ZStack {
                PillButtonLabel(title: title, expand: true)
                if busy {
                    DSSpinner(size: 16, tint: STVTheme.onAccent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, DS.Space.s18)
                }
            }
        }
        .buttonStyle(PressScale())
        .disabled(busy || !enabled)
        .opacity(enabled || busy ? 1 : 0.45)
    }
}

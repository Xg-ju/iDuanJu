import SwiftUI

/// 外观与主题 → 自定义字体 → 「更多局部字体设置」：按界面角色单独覆盖字体 / 字号 / 字重。
/// 未覆盖的角色一律跟随全局，修改全局字号或字体时同步刷新。
struct FontRoleSettingsView: View {
    @ObservedObject private var roles = AppFontRoleStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editing: FontRole?

    var body: some View {
        AppModalContainer(
            title: "局部字体设置",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Text("局部设置优先于全局。选「跟随全局」的角色会随全局字体与字号即时刷新。")
                    .dsFont(12, relativeTo: .caption, role: .body)
                    .foregroundStyle(STVTheme.tertiary)
                    .padding(.horizontal, 20)

                DSSection("按角色覆盖") {
                    ForEach(FontRole.allCases) { role in
                        DSRow(role.title,
                              icon: icon(for: role),
                              subtitle: role.detail,
                              value: summary(role),
                              chevron: true,
                              action: {
                            DS.tick()
                            editing = role
                        })
                        .accessibilityIdentifier("fontrole.\(role.rawValue)")
                    }
                }

                DSSection(footer: "只影响字体与字号，不改动排版间距与配色。") {
                    DSRow("全部恢复跟随全局", icon: "arrow.counterclockwise", role: .destructive, action: {
                        DS.tick()
                        roles.resetAll()
                    })
                    .disabled(roles.customisedCount == 0)
                }
            }
            .padding(.vertical, 16)
            .padding(.bottom, 16)
        }
        .sheet(item: $editing) { role in
            FontRoleEditorView(role: role)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.hidden)
        }
    }

    private func summary(_ role: FontRole) -> String {
        guard let o = roles.override(for: role) else { return "跟随全局" }
        var parts: [String] = []
        if let s = o.scale { parts.append("\(Int((s * 100).rounded()))%") }
        if let w = o.weight { parts.append("字重 \(w)") }
        if let f = o.family { parts.append(f == "system" ? "系统字体" : f) }
        return parts.isEmpty ? "跟随全局" : parts.joined(separator: " · ")
    }

    private func icon(for role: FontRole) -> String {
        switch role {
        case .nav: return "rectangle.topthird.inset.filled"
        case .title: return "textformat.size"
        case .account: return "person.crop.circle"
        case .body: return "list.bullet"
        case .button: return "capsule"
        case .number: return "number"
        case .badge: return "rosette"
        case .sheet: return "rectangle.on.rectangle"
        }
    }
}

/// 单个角色的覆盖编辑页：字号档位 / 字重 / 字体族，全部可回到「跟随全局」。
struct FontRoleEditorView: View {
    let role: FontRole

    @ObservedObject private var roles = AppFontRoleStore.shared
    @ObservedObject private var fonts = AppFontStore.shared
    @Environment(\.dismiss) private var dismiss

    private var current: FontRoleOverride { roles.override(for: role) ?? FontRoleOverride() }

    private static let scaleOptions: [Double] = [0.90, 1.00, 1.15, 1.30]
    private static let weightOptions: [Int] = [300, 400, 600, 800]

    var body: some View {
        AppModalContainer(
            title: role.title,
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                preview

                VStack(alignment: .leading, spacing: 8) {
                    Text("字号倍率").dsFont(13, .semibold, relativeTo: .footnote, role: .body)
                        .foregroundStyle(STVTheme.secondary).padding(.horizontal, 20)
                    chipRow(items: Self.scaleOptions,
                            selection: current.scale,
                            title: { "\(Int(($0 * 100).rounded()))%" }) { value in
                        mutate { $0.scale = value }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("字重").dsFont(13, .semibold, relativeTo: .footnote, role: .body)
                        .foregroundStyle(STVTheme.secondary).padding(.horizontal, 20)
                    chipRow(items: Self.weightOptions,
                            selection: current.weight,
                            title: { "\($0)" }) { value in
                        mutate { $0.weight = value }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("字体").dsFont(13, .semibold, relativeTo: .footnote, role: .body)
                        .foregroundStyle(STVTheme.secondary).padding(.horizontal, 20)
                    VStack(spacing: 0) {
                        familyRow(title: "跟随全局", value: nil)
                        familyRow(title: "系统字体", value: "system")
                        ForEach(fonts.families) { family in
                            Hairline().padding(.leading, 14)
                            familyRow(title: family.title, value: family.id)
                        }
                    }
                    .dsCard(18)
                    .padding(.horizontal, 16)
                }

                DSSection {
                    DSRow("恢复该角色", icon: "arrow.counterclockwise", role: .destructive, action: {
                        DS.tick()
                        roles.reset(role)
                    })
                    .disabled(current.isInherited)
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 16)
            .padding(.bottom, 12)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("预览 · 夜行列车 第 8 话")
                .dsFont(16, .semibold, role: role)
                .foregroundStyle(STVTheme.text)
            Text("12:34 · 共 24 集 · 512.6 万热度")
                .dsFont(12, .medium, relativeTo: .caption, role: role)
                .monospacedDigit()
                .foregroundStyle(STVTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .dsCard(18)
        .padding(.horizontal, 16)
    }

    // MARK: 控件

    /// 一行可横向滚动的 chip 选项，第一项固定为「跟随全局」。
    private func chipRow<T: Hashable>(items: [T],
                                      selection: T?,
                                      title: @escaping (T) -> String,
                                      onPick: @escaping (T?) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(text: "跟随全局", on: selection == nil) { onPick(nil) }
                ForEach(items, id: \.self) { item in
                    chip(text: title(item), on: selection == item) { onPick(item) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
    }

    private func chip(text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            withAnimation(DS.select) { action() }
        } label: {
            Text(text)
                .dsFont(13, on ? .semibold : .regular, relativeTo: .footnote, role: .button)
                .foregroundStyle(on ? STVTheme.accentOnPrimary : STVTheme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(on ? STVTheme.accentPrimary : STVTheme.glass, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func familyRow(title: String, value: String?) -> some View {
        let on = current.family == value
        return Button {
            guard !on else { return }
            DS.tick()
            withAnimation(DS.select) { mutate { $0.family = value } }
        } label: {
            HStack(spacing: 10) {
                Text(title)
                    .dsFont(15, .medium, role: .body)
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if on {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.stv(17, weight: .semibold, role: .body))
                        .foregroundStyle(STVTheme.accentPrimary)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(DSRowPress())
    }

    private func mutate(_ change: (inout FontRoleOverride) -> Void) {
        var next = current
        change(&next)
        roles.set(next, for: role)
    }
}

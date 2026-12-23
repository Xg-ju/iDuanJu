import SwiftUI

/// 「自定义高亮」调色板弹窗：竖向列表（推荐预设 8 个 + 我的自定义最多 4 个 + 彩虹圈取色 + 恢复默认）。
///
/// - 进入时记一份颜色快照，点「取消」原样回滚，点「完成」才保留（选色是实时预览的）；
/// - 预设不可删，自定义色长按可编辑颜色 / 重命名 / 删除；删除正在用的自定义色自动回退荧光绿；
/// - 彩虹圈是唯一的自定义添加入口（不再有单独的「＋」按钮，也没有「无色 / 系统色」）。
struct AccentPaletteSheet: View {
    @ObservedObject private var accent = AppAccentStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var snapshot: AppAccentStore.Snapshot?
    @State private var showPicker = false
    @State private var editingHex: String?
    @State private var renamingHex: String?
    @State private var renameText = ""
    @State private var toast: String?

    var body: some View {
        AppModalContainer(
            title: "自定义高亮",
            cancelTitle: "取消",
            confirmTitle: "完成",
            onCancel: {
                if let snapshot { accent.restore(snapshot) }
                dismiss()
            },
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                presetsGroup
                customGroup
                bottomActions
                Text("选中的颜色会立即应用到全站高亮；点「取消」会恢复进入前的那一个。配置随 .idjbackup 一起备份。")
                    .font(.system(size: 11))
                    .foregroundStyle(STVTheme.textTertiary)
                    .padding(.horizontal, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
        }
        .presentationDetents([.large])
        .onAppear {
            if snapshot == nil { snapshot = accent.snapshot() }
        }
        .sheet(isPresented: $showPicker, onDismiss: { editingHex = nil }) {
            AccentPickerSheet(editingHex: editingHex)
        }
        .alert("重命名颜色", isPresented: Binding(get: { renamingHex != nil },
                                            set: { if !$0 { renamingHex = nil } })) {
            TextField("颜色名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let hex = renamingHex { accent.renameCustom(hex, to: renameText) }
            }
        } message: {
            Text("最多 8 个字；留空会回到自动生成的中文色名。")
        }
        .dsToast($toast, icon: "info.circle.fill", bottom: 12)
    }

    // MARK: 推荐预设

    private var presetsGroup: some View {
        group("推荐预设") {
            ForEach(AppAccentStore.presets) { preset in
                row(fill: AppAccentStore.fill(for: preset),
                    title: preset.title,
                    selected: accent.selectedID == preset.id,
                    detail: preset.id == "default" ? "默认" : nil,
                    action: {
                        DS.tick()
                        withAnimation(DS.select) { accent.select(preset.id) }
                    },
                    onEdit: nil, onRename: nil, onDelete: nil)
            }
            // 智能色点：跟着自定义背景图取主色（不属于 8 个固定预设，单独一行放在组尾）。
            row(fill: AppAccentStore.smartFill,
                title: "智能",
                selected: accent.isSmartSelected,
                detail: "跟随背景主色",
                symbol: "wand.and.stars",
                action: {
                    DS.tick()
                    withAnimation(DS.select) { accent.selectSmart() }
                },
                onEdit: nil, onRename: nil, onDelete: nil)
        }
    }

    // MARK: 我的自定义

    private var customGroup: some View {
        group("我的自定义") {
            if accent.customColors.isEmpty {
                Text("还没有自定义颜色，点下面的彩虹圈取一个（最多 \(AppAccentStore.maxCustomColors) 个）")
                    .font(.system(size: 12))
                    .foregroundStyle(STVTheme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 2)
            } else {
                ForEach(accent.customColors, id: \.self) { hex in
                    row(fill: AppAccentStore.fill(forHex: hex),
                        title: accent.name(forHex: hex),
                        selected: accent.isSelected(hex: hex),
                        detail: hex.uppercased(),
                        action: {
                            DS.tick()
                            withAnimation(DS.select) { accent.selectCustom(hex) }
                        },
                        onEdit: {
                            DS.tick()
                            editingHex = hex
                            showPicker = true
                        },
                        onRename: {
                            DS.tick()
                            renamingHex = hex
                            renameText = accent.customNames[hex.uppercased()] ?? accent.name(forHex: hex)
                        },
                        onDelete: {
                            DS.tick()
                            withAnimation(DS.select) { accent.deleteCustom(hex) }
                        })
                }
            }
        }
    }

    // MARK: 底部：彩虹圈取色 + 恢复默认

    private var bottomActions: some View {
        HStack(spacing: 10) {
            Button {
                DS.tick()
                guard accent.canAddCustom else {
                    toast = "最多添加 \(AppAccentStore.maxCustomColors) 个自定义颜色，长按色点可删除"
                    return
                }
                editingHex = nil
                showPicker = true
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .strokeBorder(
                                AngularGradient(
                                    colors: [Color(red: 1, green: 0.23, blue: 0.19), .orange, .yellow,
                                             .green, .cyan, .blue, .purple, Color(red: 1, green: 0.23, blue: 0.19)],
                                    center: .center
                                ),
                                lineWidth: 2.4
                            )
                            .frame(width: 22, height: 22)
                        Circle()
                            .fill(accent.displayColor)
                            .frame(width: 11, height: 11)
                    }
                    .frame(width: 26, height: 26)
                    Text("自定义取色")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(STVTheme.text)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(STVTheme.glassBackground, in: Capsule())
                .overlay(Capsule().stroke(STVTheme.cardBorder, lineWidth: 0.7))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("accent.palette.picker")

            Button {
                DS.tick()
                withAnimation(DS.select) { accent.reset() }
            } label: {
                Text("恢复默认")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(accent.isDefault ? STVTheme.textTertiary : STVTheme.text)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(STVTheme.glassBackground, in: Capsule())
                    .overlay(Capsule().stroke(STVTheme.cardBorder, lineWidth: 0.7))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(accent.isDefault)
            .accessibilityIdentifier("accent.palette.reset")
        }
    }

    // MARK: 组件

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(STVTheme.textSecondary)
                .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 2) {
                content()
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(STVTheme.borderSubtle, lineWidth: 0.7))
        }
    }

    private func row(fill: Color,
                     title: String,
                     selected: Bool,
                     detail: String? = nil,
                     symbol: String? = nil,
                     action: @escaping () -> Void,
                     onEdit: (() -> Void)?,
                     onRename: (() -> Void)?,
                     onDelete: (() -> Void)?) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(fill)
                        .overlay { Circle().strokeBorder(STVTheme.cardBorder, lineWidth: 0.8) }
                        .frame(width: 24, height: 24)
                    if let symbol, !selected {
                        Image(systemName: symbol)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(onColor(for: fill).opacity(0.85))
                    }
                }
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(STVTheme.textPrimary)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(STVTheme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(STVTheme.accentPrimary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 46)
            .background(selected ? STVTheme.accentSoftBackground : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let onEdit {
                Button { onEdit() } label: { Label("编辑颜色", systemImage: "pencil") }
            }
            if let onRename {
                Button { onRename() } label: { Label("重命名", systemImage: "character.cursor.ibeam") }
            }
            if let onDelete {
                Button(role: .destructive) { onDelete() } label: { Label("删除这个颜色", systemImage: "trash") }
            }
            if let onEdit {
                Divider()
                Button {
                    DS.tick()
                    withAnimation(DS.select) { accent.reset() }
                } label: {
                    Label("恢复默认高亮", systemImage: "arrow.counterclockwise")
                }
                .disabled(accent.isDefault)
            }
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 色点上的图标 / 对勾颜色：按底色亮度选黑或白。
    private func onColor(for fill: Color) -> Color {
        let resolved = UIColor(fill).resolvedColor(with: UITraitCollection.current)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else { return .white }
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        return luma > 0.62 ? Color(white: 0.05) : .white
    }
}

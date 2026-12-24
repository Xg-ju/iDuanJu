import SwiftUI

/// 「高亮」调色板弹窗：顶部实时预览 + 5 列色点网格 + 底部「自定义取色」一行入口。
///
/// - 进入时记一份颜色快照，点「取消」原样回滚，点「完成」才保留（选色是实时预览的，
///   预览区的主按钮 / 描边 chip / 开关 / tab 下划线随选中色即时变）；
/// - 网格顺序：推荐预设 9 个 → 智能（跟随背景主色）→ 我的自定义（最多 4 个），
///   选中色点双圈描边；预设不可删，自定义色长按可编辑颜色 / 重命名 / 删除，
///   删除正在用的自定义色自动回退默认晴空青；
/// - 底部一行是唯一的自定义添加入口，进现有取色页（色轮 / 系统取色器 / Hex），
///   取色逻辑与即时生效 / 取消语义不变（没有「无色 / 系统色」）。
struct AccentPaletteSheet: View {
    @ObservedObject private var accent = AppAccentStore.shared
    @ObservedObject private var theme = AppThemeStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var snapshot: AppAccentStore.Snapshot?
    /// 只有点「完成」才保留选色；下拉关闭与点「取消」等同，一律回滚快照。
    @State private var confirmed = false
    @State private var showPicker = false
    @State private var showAITheme = false
    @State private var editingHex: String?
    @State private var renamingHex: String?
    @State private var renameText = ""
    @State private var toast: String?
    /// 预览区开关的本地状态（纯演示，不落任何偏好）。
    @State private var previewSwitchOn = true

    var body: some View {
        AppModalContainer(
            title: "高亮",
            cancelTitle: "取消",
            confirmTitle: "完成",
            onCancel: {
                if let snapshot { accent.restore(snapshot) }
                dismiss()
            },
            onConfirm: { confirmed = true; dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                if theme.visualTheme == .doodleGold {
                    // 手绘金接管明示：主题把高亮切成鎏金，在这里改选会覆盖；
                    // 没改选就切回默认主题时，恢复进手绘金之前的高亮。
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "paintbrush.pointed")
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(STVTheme.accentPrimary)
                        Text("当前是手绘金主题，高亮由主题接管为鎏金。在这里改选会覆盖接管；不改选、切回默认主题时恢复之前的高亮。")
                            .font(.stv(12))
                            .foregroundStyle(STVTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dsCard(DS.Radius.lg)
                    .accessibilityIdentifier("accent.palette.doodleGoldNote")
                }
                previewCard
                VStack(alignment: .leading, spacing: DS.Space.s10) {
                    dotGrid
                    gridCaption
                }
                pickerRow
                aiThemeRow
                Text("选中的颜色会立即应用到全站高亮；点「取消」会恢复进入前的那一个。配置随 .idjbackup 一起备份。")
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
                    .padding(.horizontal, DS.Space.xxs)
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
        .onAppear {
            if snapshot == nil { snapshot = accent.snapshot() }
        }
        .onDisappear {
            // 下拉关闭不走 onCancel：未确认就消失 = 取消，回滚进入前的颜色。
            if !confirmed, let snapshot { accent.restore(snapshot) }
        }
        .sheet(isPresented: $showPicker, onDismiss: { editingHex = nil }) {
            AccentPickerSheet(editingHex: editingHex)
        }
        .sheet(isPresented: $showAITheme, onDismiss: {
            // AI 配色已直接应用：刷新回滚快照，点「取消」只回滚之后的手动改选，不撤销 AI 结果。
            snapshot = accent.snapshot()
        }) {
            AISuiteView(initialTool: .theme)
                .presentationDetents([.fraction(0.8), .large])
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
        .dsToast($toast, icon: "info.circle.fill", bottom: DS.Metric.toastSheetBottom)
    }

    // MARK: 顶部实时预览

    /// 预览动画的触发键：选中 id 或自定义 hex 一变，预览区颜色平滑过渡到新色。
    private var previewKey: String { "\(accent.selectedID)|\(accent.customHex ?? "")" }

    /// 预览标题右侧的补充说明（默认 / 跟随背景主色 / 自定义 hex）。
    private var currentDetail: String? {
        if accent.isSmartSelected { return "跟随背景主色" }
        if accent.selectedID == "custom" { return accent.customHex?.uppercased() }
        if accent.selectedID == AppAccentStore.defaultPresetID { return "默认" }
        return nil
    }

    /// 主按钮 / 描边 chip / 开关 / tab 下划线四件套，全部用当前选中色渲染：
    /// 选色走 store 即时生效，这里只读 `STVTheme` 的 accent 语义色，不另存一份颜色。
    private var previewCard: some View {
        VStack(alignment: .leading, spacing: DS.Space.s14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前高亮")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                    Text(accent.title)
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(STVTheme.textPrimary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let currentDetail {
                    Text(currentDetail)
                        .font(.stv(11))
                        .monospacedDigit()
                        .foregroundStyle(STVTheme.textTertiary)
                        .lineLimit(1)
                }
            }
            HStack(spacing: DS.Space.s10) {
                // 主按钮（实底 + onAccent 前景）。
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.stv(11, weight: .bold))
                    Text("立即播放")
                        .font(.stv(14, weight: .semibold))
                }
                .foregroundStyle(STVTheme.accentOnPrimary)
                .padding(.horizontal, DS.Space.page)
                .frame(height: 40)
                .background(STVTheme.accentPrimary, in: Capsule())
                .accessibilityHidden(true)
                // 描边 chip（软底 + accent 描边与文字）。
                HStack(spacing: 5) {
                    Image(systemName: "checkmark")
                        .font(.stv(10, weight: .bold))
                    Text("已关注")
                        .font(.stv(13, weight: .medium))
                }
                .foregroundStyle(STVTheme.accentPrimary)
                .padding(.horizontal, DS.Space.md)
                .frame(height: 34)
                .background(STVTheme.accentSoftBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(STVTheme.accentBorder, lineWidth: 1))
                .accessibilityHidden(true)
                Spacer(minLength: 0)
                // 真开关组件（本地状态演示，轨道色即当前高亮）。
                DSSwitchControl(isOn: $previewSwitchOn, label: "预览开关")
            }
            previewTabs
        }
        .padding(16)
        .dsCard(DS.Radius.lg)
        .animation(DS.select, value: previewKey)
    }

    /// tab 下划线预览：选中 tab 文字与下划线用当前高亮，其余走三级文字。
    private var previewTabs: some View {
        HStack(alignment: .bottom, spacing: 22) {
            previewTab("推荐", selected: true)
            previewTab("热门", selected: false)
            previewTab("最新", selected: false)
            Spacer(minLength: 0)
        }
        .background(alignment: .bottom) {
            Rectangle()
                .fill(STVTheme.divider)
                .frame(height: 0.7)
        }
        .accessibilityHidden(true)
    }

    private func previewTab(_ title: String, selected: Bool) -> some View {
        VStack(spacing: 7) {
            Text(title)
                .font(.stv(14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? STVTheme.accentPrimary : STVTheme.textTertiary)
            Capsule()
                .fill(selected ? STVTheme.accentPrimary : Color.clear)
                .frame(width: 26, height: 3)
        }
    }

    // MARK: 色点网格（预设 + 智能 + 我的自定义，5 列）

    /// 网格里一个色点的展示数据。`customHex` 非 nil 表示我的自定义色（带长按菜单）。
    private struct DotItem: Identifiable {
        let id: String
        let fill: Color
        let title: String
        let a11yLabel: String
        let selected: Bool
        var symbol: String? = nil
        var customHex: String? = nil
        let action: @MainActor () -> Void
    }

    private var dots: [DotItem] {
        var items: [DotItem] = AppAccentStore.presets.map { preset in
            DotItem(id: preset.id,
                    fill: AppAccentStore.fill(for: preset),
                    title: preset.title,
                    a11yLabel: preset.id == AppAccentStore.defaultPresetID ? "\(preset.title)，默认" : preset.title,
                    selected: accent.selectedID == preset.id,
                    action: {
                        DS.tick()
                        withAnimation(DS.select) { accent.select(preset.id) }
                    })
        }
        // 智能色点：跟着自定义背景图取主色，和预设同排进网格（排在预设之后）。
        items.append(DotItem(id: AppAccentStore.smartID,
                             fill: AppAccentStore.smartFill,
                             title: "智能",
                             a11yLabel: "智能，跟随背景主色",
                             selected: accent.isSmartSelected,
                             symbol: "wand.and.stars",
                             action: {
                                 DS.tick()
                                 withAnimation(DS.select) { accent.selectSmart() }
                             }))
        // 我的自定义：接在智能之后，长按可编辑 / 重命名 / 删除。
        items += accent.customColors.map { hex in
            DotItem(id: "custom-\(hex.uppercased())",
                    fill: AppAccentStore.fill(forHex: hex),
                    title: accent.name(forHex: hex),
                    a11yLabel: "\(accent.name(forHex: hex))，\(hex.uppercased())",
                    selected: accent.isSelected(hex: hex),
                    customHex: hex,
                    action: {
                        DS.tick()
                        withAnimation(DS.select) { accent.selectCustom(hex) }
                    })
        }
        return items
    }

    private var dotGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                  spacing: DS.Space.s14) {
            ForEach(dots) { dot in
                dotCell(dot)
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 10)
        .dsCard(DS.Radius.lg)
    }

    @ViewBuilder
    private func dotCell(_ dot: DotItem) -> some View {
        if let hex = dot.customHex {
            dotButton(dot)
                .contextMenu { customMenu(hex) }
        } else {
            dotButton(dot)
        }
    }

    private func dotButton(_ dot: DotItem) -> some View {
        Button { dot.action() } label: {
            VStack(spacing: 7) {
                dotMark(dot)
                Text(dot.title)
                    .font(.stv(11, weight: dot.selected ? .semibold : .regular))
                    .foregroundStyle(dot.selected ? STVTheme.textPrimary : STVTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dot.a11yLabel)
        .accessibilityHint(dot.customHex != nil ? "长按可编辑、重命名或删除" : "")
        .accessibilityAddTraits(dot.selected ? .isSelected : [])
    }

    /// 大圆点本体：选中时双圈描边（内圈实色、外圈同色淡圈）+ 对勾；
    /// 占位尺寸固定，选中圈出现 / 消失不挤动网格。智能未选中时点内是魔杖图标。
    private func dotMark(_ dot: DotItem) -> some View {
        ZStack {
            if dot.selected {
                Circle()
                    .strokeBorder(dot.fill.opacity(0.35), lineWidth: 1.5)
                    .frame(width: 59, height: 59)
                    .transition(.opacity)
                Circle()
                    .strokeBorder(dot.fill, lineWidth: 2.5)
                    .frame(width: 53, height: 53)
                    .transition(.opacity)
            }
            Circle()
                .fill(dot.fill)
                .overlay { Circle().strokeBorder(STVTheme.cardBorder, lineWidth: 0.8) }
                .frame(width: 46, height: 46)
            if dot.selected {
                Image(systemName: "checkmark")
                    .font(.stv(15, weight: .heavy))
                    .foregroundStyle(onColor(for: dot.fill))
                    .transition(.opacity)
            } else if let symbol = dot.symbol {
                Image(systemName: symbol)
                    .font(.stv(14, weight: .semibold))
                    .foregroundStyle(onColor(for: dot.fill).opacity(0.9))
            }
        }
        .frame(width: 54, height: 60)
    }

    /// 自定义色的长按菜单（与旧列表行一致：编辑 / 重命名 / 删除 + 恢复默认）。
    @ViewBuilder
    private func customMenu(_ hex: String) -> some View {
        Button {
            DS.tick()
            editingHex = hex
            showPicker = true
        } label: {
            Label("编辑颜色", systemImage: "pencil")
        }
        Button {
            DS.tick()
            renamingHex = hex
            renameText = accent.customNames[hex.uppercased()] ?? accent.name(forHex: hex)
        } label: {
            Label("重命名", systemImage: "character.cursor.ibeam")
        }
        Button(role: .destructive) {
            DS.tick()
            withAnimation(DS.select) { accent.deleteCustom(hex) }
        } label: {
            Label("删除这个颜色", systemImage: "trash")
        }
        Divider()
        Button {
            DS.tick()
            withAnimation(DS.select) { accent.reset() }
        } label: {
            Label("恢复默认高亮", systemImage: "arrow.counterclockwise")
        }
        .disabled(accent.isDefault)
    }

    /// 网格下说明 + 恢复默认（默认色点本身也能选回，这里保留显式入口与旧标识）。
    private var gridCaption: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(accent.customColors.isEmpty
                 ? "智能跟随背景主色。点下方「自定义取色」添加自己的颜色，最多 \(AppAccentStore.maxCustomColors) 个。"
                 : "智能跟随背景主色。长按自定义色可编辑、重命名或删除，最多 \(AppAccentStore.maxCustomColors) 个。")
                .font(.stv(11))
                .foregroundStyle(STVTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                DS.tick()
                withAnimation(DS.select) { accent.reset() }
            } label: {
                Text("恢复默认")
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(accent.isDefault ? STVTheme.textTertiary : STVTheme.accentPrimary)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(accent.isDefault)
            .accessibilityIdentifier("accent.palette.reset")
        }
        .padding(.horizontal, DS.Space.xxs)
    }

    // MARK: 底部：自定义取色一行入口

    /// 唯一的自定义添加入口：进现有取色页（色轮 / 系统取色器 / Hex），
    /// 新增 / 编辑 / 即时生效语义与旧彩虹圈按钮完全一致。
    private var pickerRow: some View {
        Button {
            DS.tick()
            guard accent.canAddCustom else {
                toast = "最多添加 \(AppAccentStore.maxCustomColors) 个自定义颜色，长按色点可删除"
                return
            }
            editingHex = nil
            showPicker = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [Color(red: 1, green: 0.23, blue: 0.19), .orange, .yellow,
                                         .green, .cyan, .blue, .purple, Color(red: 1, green: 0.23, blue: 0.19)],
                                center: .center
                            ),
                            lineWidth: 3
                        )
                        .frame(width: 30, height: 30)
                    Circle()
                        .fill(accent.displayColor)
                        .frame(width: 14, height: 14)
                }
                .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("自定义取色")
                        .font(.stv(15, weight: .medium))
                        .foregroundStyle(STVTheme.textPrimary)
                    Text("色轮 · 系统取色器 · Hex")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            .padding(.horizontal, DS.Space.page)
            .frame(height: 58)
            .dsCard(DS.Radius.lg)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("accent.palette.picker")
        .accessibilityHint("打开取色页添加自定义颜色")
    }

    /// AI 配色次级入口：按氛围配高亮 + 深浅色 + 手绘金，应用后回本页预览即时跟随。
    private var aiThemeRow: some View {
        Button {
            DS.tick()
            showAITheme = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.stv(15, weight: .medium))
                    .foregroundStyle(STVTheme.textSecondary)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 帮我配色")
                        .font(.stv(15, weight: .medium))
                        .foregroundStyle(STVTheme.textPrimary)
                    Text("按氛围生成高亮 + 深浅色 + 手绘金")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            .padding(.horizontal, DS.Space.page)
            .frame(height: 58)
            .dsCard(DS.Radius.lg)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("accent.palette.aiTheme")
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

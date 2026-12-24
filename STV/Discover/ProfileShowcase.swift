import SwiftUI

// MARK: - 生日

/// 生日编辑：年-月-日，自动算星座；清空生日时星座一起消失。
struct ProfileBirthdaySheet: View {
    @ObservedObject private var store = LocalProfileStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var day = ProfileBirthdaySheet.defaultDay

    static var defaultDay: Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2004, month: 1, day: 2)) ?? Date()
    }

    private var range: ClosedRange<Date> {
        let start = Calendar(identifier: .gregorian).date(from: DateComponents(year: 1900, month: 1, day: 1)) ?? Date()
        return start...Date()
    }

    var body: some View {
        AppModalContainer(
            title: "生日",
            onCancel: { dismiss() },
            onConfirm: {
                store.birthdayText = LocalProfileStore.dayFormatter.string(from: day)
                dismiss()
            }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                    DatePicker("生日", selection: $day, in: range, displayedComponents: .date)
                        .datePickerStyle(.compact)
                        .font(.stv(15))

                    HStack(spacing: 6) {
                        Text("星座")
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.textSecondary)
                        Text(LocalProfileStore.zodiacName(for: day))
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(STVTheme.accentPrimary)
                    }

                    if store.birthdayText != nil {
                        Button(role: .destructive) {
                            store.birthdayText = nil
                            dismiss()
                        } label: {
                            Text("清除生日")
                                .font(.stv(14, weight: .medium))
                                .foregroundStyle(STVTheme.danger)
                                .frame(height: 44)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("清除生日后星座一起消失，这一行会在配了 MBTI 时只显示 MBTI。")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                }
                .padding(16)
        }
        .presentationDetents([.height(360), .large])
        .presentationDragIndicator(.hidden)
        .onAppear {
            if let saved = store.birthdayDate { day = saved }
        }
    }
}

// MARK: - MBTI

/// MBTI 选择：16 型网格，可清空；行里只显示「·INTP」，不再写「MBTI」字样。
struct ProfileMBTISheet: View {
    @ObservedObject private var store = LocalProfileStore.shared
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        AppModalContainer(
            title: "MBTI",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: DS.Space.s14) {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(LocalProfileStore.mbtiTypes, id: \.self) { type in
                            let on = store.mbti == type
                            Button {
                                DS.tick()
                                store.mbti = type
                                dismiss()
                            } label: {
                                Text(type)
                                    .font(.stv(14, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(on ? STVTheme.accentOnPrimary : STVTheme.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(on ? STVTheme.accentPrimary : STVTheme.glassBackground,
                                                in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if store.mbti != nil {
                        Button(role: .destructive) {
                            store.mbti = nil
                            dismiss()
                        } label: {
                            Text("清除 MBTI")
                                .font(.stv(14, weight: .medium))
                                .foregroundStyle(STVTheme.danger)
                                .frame(height: 44)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
        }
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
    }
}

// MARK: - 统一「个人资料与展示设置」

/// 资料编辑页（资料区 / 徽章区共用的统一弹窗，收敛批5）：
/// 顶部实时预览账号卡；资料（头像、昵称、签名、生日、MBTI、标签、会员状态）、
/// 资料卡显示开关、徽章（上限、多选、AI 设计次级入口）。
/// 主题 / 背景 / 字体 / 高亮在「外观」页，不在这里重复。
/// 结构固定：标题栏不滚、中间只有一个 ScrollView、底部留足安全内边距。
struct ProfileShowcaseSheet: View {
    @ObservedObject private var store = LocalProfileStore.shared
    @ObservedObject private var center = AchievementCenter.shared
    @Environment(\.dismiss) private var dismiss

    @State private var draftName = ""
    @State private var draftSignature = ""
    /// 子弹窗只走一个 `sheet(item:)`：同一视图叠多个 `sheet(isPresented:)` 时
    /// 只有最后一个（查看全部徽章）能弹，个性标签 / 生日 / MBTI / 头像行点了没反应。
    private enum ShowcaseSheet: Identifiable {
        case avatar, birthday, mbti, tags, allBadges, member, aiBadge
        var id: Self { self }
    }
    @State private var activeSheet: ShowcaseSheet?
    @State private var limitText = "3"
    @State private var draftLimit: Double?
    @State private var confirmDiscard = false
    @FocusState private var limitFieldFocused: Bool
    @State private var toast: String?
    @State private var loaded = false

    private var hasChanges: Bool {
        draftName != store.nickname || draftSignature != store.signature
    }

    var body: some View {
        // 统一弹窗容器：标题栏与「取消 / 保存」固定在顶，只有中间内容滚动，卡片不透明不穿透。
        AppModalContainer(
            title: "个人资料与展示设置",
            cancelTitle: "取消",
            confirmTitle: "保存",
            onCancel: {
                if hasChanges { confirmDiscard = true } else { dismiss() }
            },
            onConfirm: { commit() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                previewCard
                profileGroup
                cardDisplayGroup
                badgeGroup
                Text("改动会立刻应用到「我的」页；昵称与个性签名在点「保存」后提交，生日 / MBTI / 标签点行即可编辑。全部配置随 .idjbackup 一起备份。")
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
                    .padding(.horizontal, DS.Space.xxs)
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.fraction(0.8), .large])
        .presentationDragIndicator(.hidden)
        // 有未保存草稿时禁止下拉关闭绕过「放弃确认」：必须走取消（弹确认）或保存。
        .interactiveDismissDisabled(hasChanges)
        .confirmationDialog("放弃未保存的修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .avatar: AvatarEditorSheet()
            case .birthday: ProfileBirthdaySheet()
            case .mbti: ProfileMBTISheet()
            case .tags: TagsEditorSheet()
            case .allBadges: AchievementsView()
            case .member: MemberStatusEditorSheet()
            case .aiBadge:
                AISuiteView(initialTool: .badge)
                    .presentationDetents([.fraction(0.8), .large])
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    applyLimitText()
                    limitFieldFocused = false
                }
            }
        }
        .onAppear(perform: load)
        .dsToast($toast, icon: "info.circle.fill", bottom: DS.Metric.toastSheetBottom)
    }

    // MARK: 预览

    /// 实时预览：直接复用主页那张资料卡（同一个组件、同一套开关逻辑），改开关立刻能看到效果。
    private var previewCard: some View {
        ProfileAccountSection(embedded: true)
            .disabled(true)   // 预览只作展示，点击交给下面的实际设置行
            .allowsHitTesting(false)
            .accessibilityIdentifier("showcase.preview")
    }

    // MARK: 资料

    private var profileGroup: some View {
        group("资料") {
            Button {
                DS.tick()
                activeSheet = .avatar
            } label: {
                rowShell(title: "头像", subtitle: "照片、裁剪、形状与头像框") {
                    HStack(spacing: 8) {
                        AvatarView(size: 30)
                        chevron
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("showcase.avatar")

            field(title: "昵称", text: $draftName, placeholder: "昵称")
            field(title: "个性签名（最多 \(LocalProfileStore.signatureLimit) 字）", text: $draftSignature, placeholder: "写一句签名")
                .onChange(of: draftSignature) { value in
                    if value.count > LocalProfileStore.signatureLimit {
                        draftSignature = String(value.prefix(LocalProfileStore.signatureLimit))
                    }
                }
            editableRow(title: "生日", value: store.birthdayText.map { "\($0) \(store.zodiac ?? "")" } ?? "未设置") { activeSheet = .birthday }
            editableRow(title: "MBTI", value: store.mbti ?? "未设置") { activeSheet = .mbti }
            editableRow(title: "个性标签", value: store.tags.isEmpty ? "未设置" : store.tags.joined(separator: " · ")) { activeSheet = .tags }
            Button {
                DS.tick()
                activeSheet = .member
            } label: {
                rowShell(title: "会员状态", subtitle: "资料卡昵称旁的自定标识") {
                    HStack(spacing: 8) {
                        if store.memberEnabled {
                            MemberStatusPill(text: store.memberText, icon: store.memberIcon,
                                             color: store.memberColor)
                        } else {
                            Text("已隐藏")
                                .font(.stv(12))
                                .foregroundStyle(STVTheme.textSecondary)
                        }
                        chevron
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("showcase.member")
        }
    }

    // MARK: 资料卡显示（收敛批5从外观页移入）

    private var cardDisplayGroup: some View {
        group("资料卡显示") {
            displayToggle("显示连续天数", scope: "观影报告行里的「连续打卡 N 天」", isOn: $store.showStreak, id: "showcase.card.streak")
            displayToggle("显示生日日期", scope: "资料卡标签行里的 YYYY-MM-DD", isOn: $store.showBirthdayDate, id: "showcase.card.birthday")
            displayToggle("显示星座", scope: "资料卡标签行；关掉日期后只留星座", isOn: $store.showZodiac, id: "showcase.card.zodiac")
            displayToggle("显示 MBTI", scope: "资料卡标签行里的 16 型", isOn: $store.showMBTI, id: "showcase.card.mbti")
            displayToggle("显示已佩戴徽章", scope: "资料卡中间的佩戴徽章；关掉后只留成就入口", isOn: $store.showBadgeRow, id: "showcase.card.badges")
        }
    }

    private func displayToggle(_ title: String, scope: String, isOn: Binding<Bool>, id: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.stv(14))
                    .foregroundStyle(STVTheme.textPrimary)
                Text(scope)
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(STVTheme.accentPrimary)
                .accessibilityLabel(title)
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier(id)
    }

    private func editableRow(title: String, value: String, action: @escaping () -> Void) -> some View {
        Button { DS.tick(); action() } label: {
            rowShell(title: title, subtitle: nil) {
                HStack(spacing: 6) {
                    Text(value)
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.textSecondary)
                        .lineLimit(1)
                    chevron
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)，\(value)，点按编辑")
    }

    // MARK: 徽章

    private var badgeGroup: some View {
        group("徽章") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("佩戴上限")
                        .font(.stv(14, weight: .medium))
                        .foregroundStyle(STVTheme.textPrimary)
                    Spacer(minLength: 6)
                    Text("当前上限 \(draftLimit.map { Int($0.rounded()) } ?? center.wornLimit) / 共 \(AchievementCenter.totalBadges) 枚")
                        .font(.stv(DS.FontSize.footnote, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(STVTheme.textSecondary)
                }
                HStack(spacing: 8) {
                    stepButton("minus") { center.setWornLimit(center.wornLimit - 1); syncLimitText() }
                    ThrottledSlider(
                        value: Binding(get: { Double(center.wornLimit) },
                                       set: { center.setWornLimit(Int($0.rounded())); syncLimitText() }),
                        range: 1...Double(AchievementCenter.totalBadges),
                        step: 1, releaseOnly: true,
                        onDraft: { draft in
                            draftLimit = draft
                            if let draft { limitText = "\(Int(draft.rounded()))" }
                        }
                    )
                    .tint(STVTheme.accentPrimary)
                    stepButton("plus") { center.setWornLimit(center.wornLimit + 1); syncLimitText() }
                    // 直接输入上限：回车或失焦时生效，越界自动夹到 1…总数。
                    TextField("3", text: $limitText)
                        .font(.stv(13, weight: .semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .keyboardType(.numberPad)
                        .frame(width: 46, height: 32)
                        .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                        .focused($limitFieldFocused)
                        .onSubmit { applyLimitText() }
                        .accessibilityLabel("佩戴上限数字")
                }
                Text("已达上限再佩戴会提示「已达佩戴上限，可调整上限」；调低上限只保留前 N 枚。")
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            .padding(12)
            .dsCard(DS.Radius.lg)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("已佩戴 \(center.wornBadges.count)/\(center.wornLimit)")
                        .font(.stv(12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(STVTheme.textSecondary)
                    Spacer(minLength: 0)
                    Text("点徽章佩戴 / 取消")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 8) {
                    ForEach(BadgeSpec.all) { spec in
                        badgeCell(spec)
                    }
                }
            }
            .padding(12)
            .dsCard(DS.Radius.lg)

            Button {
                DS.tick()
                activeSheet = .allBadges
            } label: {
                rowShell(title: "查看全部徽章", subtitle: "打开成就徽章弹窗") { chevron }
            }
            .buttonStyle(.plain)
            // 徽章 AI 设计次级入口：设计会员徽章文案 / 图标 / 颜色，应用到资料卡。
            Button {
                DS.tick()
                activeSheet = .aiBadge
            } label: {
                rowShell(title: "AI 设计徽章", subtitle: "按风格生成会员徽章，应用到资料卡昵称旁") { chevron }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("showcase.aiBadge")
        }
    }

    private func badgeCell(_ spec: BadgeSpec) -> some View {
        let unlocked = center.unlockedDate(spec.id) != nil
        let worn = center.pinned.contains(spec.id)
        return Button {
            guard unlocked else {
                toast = "还没点亮这枚徽章"
                return
            }
            DS.tick()
            if !center.togglePin(spec.id) {
                toast = "已达佩戴上限（当前上限 \(center.wornLimit) 枚），可在上面调大"
            }
        } label: {
            VStack(spacing: 4) {
                BadgeMedal(spec: spec, tier: .compact, lit: unlocked, showsLock: !unlocked, worn: worn)
                    .overlay(alignment: .topTrailing) {
                        if worn {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.stv(11, weight: .bold))
                                .foregroundStyle(STVTheme.accentPrimary)
                                .background(Circle().fill(STVTheme.bgElevated))
                                .offset(x: 3, y: -3)
                        }
                    }
                Text(spec.name)
                    .font(.stv(10))
                    .foregroundStyle(unlocked ? STVTheme.textSecondary : STVTheme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(worn ? STVTheme.accentSoftBackground : Color.clear,
                        in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(spec.name)\(worn ? "，已佩戴" : "")")
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.stv(11, weight: .bold))
                .foregroundStyle(STVTheme.textPrimary)
                .frame(width: 30, height: 32)
                .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: 组件

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.stv(12, weight: .semibold))
                .foregroundStyle(STVTheme.textSecondary)
                .padding(.horizontal, DS.Space.xs)
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(12)
            .dsCard(DS.Radius.lg)
        }
    }

    private func rowShell<Accessory: View>(title: String, subtitle: String?,
                                           @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: DS.Space.s10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.stv(14))
                    .foregroundStyle(STVTheme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            accessory()
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.stv(11, weight: .semibold))
            .foregroundStyle(STVTheme.textTertiary)
    }

    private func field(title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.stv(11)).foregroundStyle(STVTheme.textTertiary)
            TextField(placeholder, text: text)
                .font(.stv(14))
                .padding(10)
                .frame(minHeight: 44)
                .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
    }

    // MARK: 动作

    private func load() {
        guard !loaded else { return }
        loaded = true
        draftName = store.nickname
        draftSignature = store.signature
        syncLimitText()
    }

    private func syncLimitText() { limitText = "\(center.wornLimit)" }

    private func applyLimitText() {
        if let value = Int(limitText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            center.setWornLimit(value)
        }
        syncLimitText()
    }

    private func commit() {
        applyLimitText()
        store.rename(draftName)
        store.setSignature(draftSignature)
        if !store.nickname.isEmpty { AchievementCenter.shared.note("identity.rename") }
        dismiss()
    }
}


// MARK: - 会员状态编辑

/// 会员状态编辑：显示开关 + 文案 + 图标 + 颜色，改动即时生效（顶部预览与资料卡同组件）。
/// 这是用户自定的资料卡标识，不代表任何平台的会员权益。
struct MemberStatusEditorSheet: View {
    @ObservedObject private var store = LocalProfileStore.shared
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        AppModalContainer(
            title: "会员状态",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                // 实时预览：昵称 + pill，和资料卡第一行同排版。
                HStack(spacing: 8) {
                    AvatarView(size: 44)
                    Text(store.nickname)
                        .dsFont(20, .heavy, relativeTo: .title3)
                        .foregroundStyle(STVTheme.textPrimary)
                        .lineLimit(1)
                    if store.memberEnabled {
                        MemberStatusPill(text: store.memberText, icon: store.memberIcon,
                                         color: store.memberColor, fontSize: 12)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dsCard(DS.Radius.lg)

                HStack(spacing: DS.Space.s10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("显示会员状态")
                            .font(.stv(14))
                            .foregroundStyle(STVTheme.textPrimary)
                        Text("关掉后资料卡昵称旁不再显示")
                            .font(.stv(11))
                            .foregroundStyle(STVTheme.textTertiary)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $store.memberEnabled)
                        .labelsHidden()
                        .tint(STVTheme.accentPrimary)
                        .accessibilityLabel("显示会员状态")
                }
                .frame(minHeight: 44)

                VStack(alignment: .leading, spacing: 6) {
                    Text("文案（最多 \(LocalProfileStore.memberTextLimit) 字）")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                    TextField("SVIP", text: $store.memberText)
                        .font(.stv(14))
                        .padding(10)
                        .frame(minHeight: 44)
                        .background(STVTheme.glassBackground,
                                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        .onChange(of: store.memberText) { value in
                            if value.count > LocalProfileStore.memberTextLimit {
                                store.memberText = String(value.prefix(LocalProfileStore.memberTextLimit))
                            }
                        }
                        .accessibilityIdentifier("member.text")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("图标")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(MemberBadgeIcon.allCases) { icon in
                            let on = store.memberIcon == icon
                            Button {
                                DS.tick()
                                store.memberIcon = icon
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: icon.symbol)
                                        .font(.stv(17, weight: .semibold))
                                    Text(icon.title)
                                        .font(.stv(10))
                                }
                                .foregroundStyle(on ? STVTheme.accentOnPrimary : STVTheme.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                                .background(on ? STVTheme.accentPrimary : STVTheme.glassBackground,
                                            in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("图标 \(icon.title)")
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("颜色")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(MemberBadgeColor.allCases) { color in
                            let on = store.memberColor == color
                            Button {
                                DS.tick()
                                store.memberColor = color
                            } label: {
                                VStack(spacing: 5) {
                                    Circle()
                                        .fill(LinearGradient(colors: color.gradient,
                                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(width: 28, height: 28)
                                        .overlay {
                                            if on {
                                                Image(systemName: "checkmark")
                                                    .font(.stv(12, weight: .bold))
                                                    .foregroundStyle(color.onColor)
                                            }
                                        }
                                        .overlay(Circle().strokeBorder(STVTheme.cardBorder, lineWidth: 0.8))
                                    Text(color.title)
                                        .font(.stv(10))
                                        .foregroundStyle(STVTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 56)
                                .background(on ? STVTheme.accentSoftBackground : Color.clear,
                                            in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("颜色 \(color.title)")
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }

                Text("这是资料卡上的自定状态标识，不代表任何平台的会员权益。")
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            .padding(16)
        }
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
    }
}

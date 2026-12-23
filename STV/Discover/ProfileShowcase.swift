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
                        .font(.system(size: 15))

                    HStack(spacing: 6) {
                        Text("星座")
                            .font(.system(size: 13))
                            .foregroundStyle(STVTheme.textSecondary)
                        Text(LocalProfileStore.zodiacName(for: day))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(STVTheme.accentPrimary)
                    }

                    if store.birthdayText != nil {
                        Button(role: .destructive) {
                            store.birthdayText = nil
                            dismiss()
                        } label: {
                            Text("清空生日")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(STVTheme.danger)
                                .frame(height: 44)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("清空生日后星座一起消失，这一行会在配了 MBTI 时只显示 MBTI。")
                        .font(.system(size: 11))
                        .foregroundStyle(STVTheme.textTertiary)
                }
                .padding(16)
        }
        .presentationDetents([.medium])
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
            VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(LocalProfileStore.mbtiTypes, id: \.self) { type in
                            let on = store.mbti == type
                            Button {
                                DS.tick()
                                store.mbti = type
                                dismiss()
                            } label: {
                                Text(type)
                                    .font(.system(size: 14, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(on ? STVTheme.accentOnPrimary : STVTheme.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(on ? STVTheme.accentPrimary : STVTheme.glassBackground,
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if store.mbti != nil {
                        Button(role: .destructive) {
                            store.mbti = nil
                            dismiss()
                        } label: {
                            Text("清空 MBTI")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(STVTheme.danger)
                                .frame(height: 44)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 统一「个人资料与展示设置」

/// 资料区 / 徽章区 / 显示设置共用的统一弹窗：
/// 顶部实时预览账号卡；资料（头像、昵称、签名、生日、MBTI）、徽章（上限、多选、主页行开关）、显示（四组开关）。
/// 结构固定：标题栏不滚、中间只有一个 ScrollView、底部留足安全内边距。
struct ProfileShowcaseSheet: View {
    @ObservedObject private var store = LocalProfileStore.shared
    @ObservedObject private var center = AchievementCenter.shared
    @Environment(\.dismiss) private var dismiss

    @State private var draftName = ""
    @State private var draftSignature = ""
    @State private var limitText = "3"
    @State private var showAvatar = false
    @State private var showBirthday = false
    @State private var showMBTI = false
    @State private var showAllBadges = false
    @State private var confirmDiscard = false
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
                badgeGroup
                showGroup
                Text("改动会立刻应用到「我的」页；昵称与签名在点「保存」后提交。全部配置随 .idjbackup 一起备份。")
                    .font(.system(size: 11))
                    .foregroundStyle(STVTheme.textTertiary)
                    .padding(.horizontal, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
        }
        .presentationDetents([.large])
        .confirmationDialog("放弃未保存的修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .sheet(isPresented: $showAvatar) { AvatarEditorSheet() }
        .sheet(isPresented: $showBirthday) { ProfileBirthdaySheet() }
        .sheet(isPresented: $showMBTI) { ProfileMBTISheet() }
        .sheet(isPresented: $showAllBadges) { AchievementsView() }
        .onAppear(perform: load)
        .dsToast($toast, icon: "info.circle.fill", bottom: 12)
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
                showAvatar = true
            } label: {
                rowShell(title: "头像", subtitle: "形状、头像框、裁剪与缩放") {
                    HStack(spacing: 8) {
                        AvatarView(size: 30)
                        chevron
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("showcase.avatar")

            field(title: "昵称", text: $draftName, placeholder: "昵称")

            VStack(alignment: .leading, spacing: 6) {
                Text("个性签名").font(.system(size: 11)).foregroundStyle(STVTheme.textTertiary)
                TextField("最多 \(LocalProfileStore.signatureLimit) 字", text: $draftSignature, axis: .vertical)
                    .font(.system(size: 14))
                    .lineLimit(1...2)
                    .padding(10)
                    .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onChange(of: draftSignature) { value in
                        if value.count > LocalProfileStore.signatureLimit {
                            draftSignature = String(value.prefix(LocalProfileStore.signatureLimit))
                        }
                    }
            }

            Button {
                DS.tick()
                showBirthday = true
            } label: {
                rowShell(title: "生日", subtitle: "选了年月日会自动算星座") {
                    HStack(spacing: 8) {
                        Text(store.birthdayText.map { "\($0) \(store.zodiac ?? "")" } ?? "未设置")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(STVTheme.textSecondary)
                        chevron
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("showcase.birthday")

            Button {
                DS.tick()
                showMBTI = true
            } label: {
                rowShell(title: "MBTI", subtitle: "16 型选择，可清空") {
                    HStack(spacing: 8) {
                        Text(store.mbti ?? "未设置")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(STVTheme.textSecondary)
                        chevron
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("showcase.mbti")
        }
    }

    // MARK: 徽章

    private var badgeGroup: some View {
        group("徽章") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("佩戴上限")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(STVTheme.textPrimary)
                    Spacer(minLength: 6)
                    Text("当前上限 \(center.wornLimit) / 共 \(AchievementCenter.totalBadges) 枚")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(STVTheme.textSecondary)
                }
                HStack(spacing: 8) {
                    stepButton("minus") { center.setWornLimit(center.wornLimit - 1); syncLimitText() }
                    Slider(
                        value: Binding(get: { Double(center.wornLimit) },
                                       set: { center.setWornLimit(Int($0.rounded())); syncLimitText() }),
                        in: 1...Double(AchievementCenter.totalBadges),
                        step: 1
                    )
                    .tint(STVTheme.accentPrimary)
                    stepButton("plus") { center.setWornLimit(center.wornLimit + 1); syncLimitText() }
                    // 直接输入上限：回车或失焦时生效，越界自动夹到 1…总数。
                    TextField("3", text: $limitText)
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .keyboardType(.numberPad)
                        .frame(width: 46, height: 32)
                        .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .onSubmit { applyLimitText() }
                        .accessibilityLabel("佩戴上限数字")
                }
                Text("已达上限再佩戴会提示「已达佩戴上限，可调整上限」；调低上限只保留前 N 枚。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            .padding(12)
            .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("已佩戴 \(center.wornBadges.count)/\(center.wornLimit)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(STVTheme.textSecondary)
                    Spacer(minLength: 0)
                    Text("点徽章佩戴 / 取消")
                        .font(.system(size: 10.5))
                        .foregroundStyle(STVTheme.textTertiary)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 8) {
                    ForEach(BadgeSpec.all) { spec in
                        badgeCell(spec)
                    }
                }
            }
            .padding(12)
            .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button {
                DS.tick()
                showAllBadges = true
            } label: {
                rowShell(title: "查看全部徽章", subtitle: "打开成就徽章弹窗") { chevron }
            }
            .buttonStyle(.plain)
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
                BadgeMedal(spec: spec, size: 34, lit: unlocked, showsLock: !unlocked)
                    .overlay(alignment: .topTrailing) {
                        if worn {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(STVTheme.accentPrimary)
                                .background(Circle().fill(STVTheme.bgElevated))
                                .offset(x: 3, y: -3)
                        }
                    }
                Text(spec.name)
                    .font(.system(size: 8.5))
                    .foregroundStyle(unlocked ? STVTheme.textSecondary : STVTheme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(worn ? STVTheme.accentSoftBackground : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(STVTheme.textPrimary)
                .frame(width: 30, height: 32)
                .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: 显示

    private var showGroup: some View {
        group("显示") {
            toggleRow("显示已使用天数", subtitle: "昵称旁边的「已使用 N 天」", isOn: $store.showDays)
            toggleRow("显示连续天数", subtitle: "昵称旁边的「连续 N 天」", isOn: $store.showStreak)
            toggleRow("显示生日日期", subtitle: "资料区第三行里的 YYYY-MM-DD", isOn: $store.showBirthdayDate)
            toggleRow("显示星座", subtitle: "关掉日期后只留星座就是「仅显示星座」", isOn: $store.showZodiac)
            toggleRow("显示 MBTI", subtitle: "资料区第三行里的 16 型", isOn: $store.showMBTI)
            toggleRow("显示已佩戴徽章行", subtitle: "账号卡底部那一行徽章", isOn: $store.showBadgeRow)
        }
    }

    // MARK: 组件

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(STVTheme.textSecondary)
                .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(12)
            .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(STVTheme.borderSubtle, lineWidth: 0.7))
        }
    }

    private func rowShell<Accessory: View>(title: String, subtitle: String?,
                                           @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(STVTheme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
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
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(STVTheme.textTertiary)
    }

    private func field(title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11)).foregroundStyle(STVTheme.textTertiary)
            TextField(placeholder, text: text)
                .font(.system(size: 14))
                .padding(10)
                .frame(minHeight: 44)
                .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func toggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(STVTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(STVTheme.accentPrimary)
        }
        .frame(minHeight: 44)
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

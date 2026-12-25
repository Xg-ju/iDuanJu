import SwiftUI
import UIKit
import CoreText
import UniformTypeIdentifiers

/// 自定义字体：从「文件」里导入 .ttf/.otf/.ttc，进程内注册后按字体族应用到全局。
/// 字体文件存在 Application Support/STVFonts/，选择记录在 UserDefaults。
final class AppFontStore: ObservableObject {
    static let shared = AppFontStore()

    struct Family: Identifiable, Hashable, Codable {
        /// 字体族名（同时用作 id），例如 "PingFang SC"。
        let id: String
        /// Application Support/STVFonts 下的文件名。
        let fileName: String
        var title: String { id }
    }

    /// 给 `dsFont` 这种非隔离上下文同步取用。
    nonisolated(unsafe) static var activeFamily: String?

    private static let selectedKey = "stv.font.selected"
    private static let familiesKey = "stv.font.families"

    @Published private(set) var families: [Family] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var isImporting = false
    @Published var lastError: String?

    private static var dirURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("STVFonts", isDirectory: true)
    }

    private init() {
        families = Self.loadFamilies().filter { family in
            guard let url = Self.dirURL?.appendingPathComponent(family.fileName),
                  FileManager.default.fileExists(atPath: url.path) else { return false }
            return Self.register(url) != nil
        }
        let saved = UserDefaults.standard.string(forKey: Self.selectedKey)
        if let saved, families.contains(where: { $0.id == saved }) {
            selectedID = saved
        } else {
            selectedID = nil
        }
        Self.activeFamily = selectedID
    }

    var isEnabled: Bool { selectedID != nil }

    var currentTitle: String { selectedID ?? "系统字体" }

    // MARK: Actions

    @discardableResult
    func importFont(from url: URL) -> Family? {
        isImporting = true
        defer { isImporting = false }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let dir = Self.dirURL else { lastError = "无法访问字体目录"; return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let ext = url.pathExtension.isEmpty ? "ttf" : url.pathExtension.lowercased()
        let base = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
        // 内容哈希做后缀：hashValue 每进程随机，重导入同文件会生成新名成孤儿、
        // 同 base 名还会碰撞覆盖另一族。FNV-1a 分块读，跨启动稳定。
        let fileName = "\(base)-\(Self.stableHashSuffix(of: url)).\(ext)"
        let dest = dir.appendingPathComponent(fileName)
        do {
            if FileManager.default.fileExists(atPath: dest.path) { try? FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            lastError = "字体导入失败：\(error.localizedDescription)"
            return nil
        }

        guard let family = Self.register(dest) else {
            try? FileManager.default.removeItem(at: dest)
            lastError = "这个文件里没有可用字体（需 .ttf / .otf / .ttc）"
            return nil
        }
        let entry = Family(id: family, fileName: fileName)
        if let idx = families.firstIndex(where: { $0.id == family }) {
            // 同族重导入（更新版/换文件）：更新登记并删旧文件，不再静默保留旧登记。
            let old = families[idx]
            if old.fileName != fileName {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(old.fileName))
            }
            families[idx] = entry
        } else {
            families.append(entry)
        }
        Self.saveFamilies(families)
        lastError = nil
        select(entry.id)
        return entry
    }

    func select(_ id: String?) {
        if let id, families.contains(where: { $0.id == id }) {
            selectedID = id
            Self.activeFamily = id
        } else {
            selectedID = nil
            Self.activeFamily = nil
        }
        UserDefaults.standard.set(selectedID as Any, forKey: Self.selectedKey)
    }

    func remove(_ family: Family) {
        if let url = Self.dirURL?.appendingPathComponent(family.fileName) {
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
            try? FileManager.default.removeItem(at: url)
        }
        families.removeAll { $0.id == family.id }
        Self.saveFamilies(families)
        if selectedID == family.id { select(nil) }
    }

    // MARK: Persistence / registration

    /// FNV-1a 64 位内容哈希（取低 40 位十六进制），分块读避免大字体整文件进内存。
    private static func stableHashSuffix(of url: URL) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                for byte in chunk {
                    hash ^= UInt64(byte)
                    hash &*= 0x100000001b3
                }
            }
        }
        return String(hash & 0xffffffffff, radix: 16)
    }

    private static func loadFamilies() -> [Family] {
        guard let data = UserDefaults.standard.data(forKey: familiesKey),
              let list = try? JSONDecoder().decode([Family].self, from: data) else { return [] }
        return list
    }

    private static func saveFamilies(_ list: [Family]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: familiesKey)
    }

    private static func register(_ url: URL) -> String? {
        var cfError: Unmanaged<CFError>?
        _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &cfError)
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
        guard let descriptor = descriptors?.first,
              let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String,
              !family.isEmpty else { return nil }
        return family
    }
}

extension Font {
    /// 全局字体入口：设了自定义字体就用它，否则回落系统字体。
    /// `design` 不是 `.default`（等宽代码块）时保持系统字体，避免等宽排版被打乱。
    static func stv(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default, role: FontRole? = nil) -> Font {
        // 全局字号倍率 + 角色覆盖都在这里收口，所有调用点自动跟随。
        let resolvedSize = AppTextStore.scaled(size, role: role)
        let resolvedWeight = AppTextStore.weight(weight, role: role)
        if design == .default {
            switch AppTextStore.familyResolution(role: role) {
            case .custom(let roleFamily):
                return .custom(roleFamily, size: resolvedSize).weight(resolvedWeight)
            case .system:
                return .system(size: resolvedSize, weight: resolvedWeight, design: design)
            case .inherit:
                break
            }
            if let family = AppFontStore.activeFamily {
                return .custom(family, size: resolvedSize).weight(resolvedWeight)
            }
        }
        return .system(size: resolvedSize, weight: resolvedWeight, design: design)
    }
}

/// 设置 - 外观与主题 里的「自定义字体」面板。
struct AppFontSettingsView: View {
    @ObservedObject private var store = AppFontStore.shared
    @ObservedObject private var text = AppTextStore.shared
    @ObservedObject private var roles = AppFontRoleStore.shared
    @Environment(\.colorScheme) private var scheme
    @State private var message: String?
    @State private var showImporter = false
    /// 对比度过低、尚未应用的待确认字体颜色（拦截不落盘，确认后才写入当前模式那一份）。
    @State private var pendingLowContrast: PendingFontColor?

    private struct PendingFontColor {
        let color: Color
        let ratio: Double
        let isDark: Bool
    }

    /// ttf/otf/ttc/.font 都放行，避免文件置灰。
    private var importTypes: [UTType] {
        var types: [UTType] = []
        for ext in ["ttf", "otf", "ttc", "font"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        types.append(.data)
        return types
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                fontRow(title: "系统字体", subtitle: "跟随 iOS 默认字体", id: nil)
                ForEach(store.families) { family in
                    Divider().overlay(STVTheme.cardBorder)
                    fontRow(title: family.title, subtitle: family.fileName, id: family.id)
                }
            }
            .background(STVTheme.card, in: RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))

            Button {
                DS.tick()
                showImporter = true
            } label: {
                HStack(spacing: 8) {
                    if store.isImporting {
                        DSSpinner(tint: STVTheme.onAccent)
                    } else {
                        Image(systemName: "plus.circle.fill")
                    }
                    Text(store.isImporting ? "正在导入…" : "从文件导入字体")
                        .dsFont(15, .semibold, relativeTo: .subheadline)
                }
                .foregroundStyle(STVTheme.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(STVTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.isImporting)

            Text("支持 .ttf / .otf / .ttc。导入后点一下字体名即可全局应用，随时可以切回系统字体。")
                .dsFont(12, relativeTo: .caption, role: .body)
                .foregroundStyle(STVTheme.tertiary)

            sizeCard
            fontColorCard

            // 局部字体设置入口已移除，但旧存量/备份恢复的角色覆盖仍生效；
            // 给一个清除入口，否则用户无处可清。
            if roles.customisedCount > 0 {
                Button(role: .destructive) {
                    DS.tick()
                    roles.resetAll()
                    message = "已清除局部字体覆盖"
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "eraser")
                        Text("清除局部字体覆盖（\(roles.customisedCount) 个角色）")
                            .dsFont(14, .medium, relativeTo: .subheadline)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(STVTheme.accentWarm)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(STVTheme.card, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let error = store.lastError {
                Text(error)
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.accentWarm)
            }
        }
        .padding(16)
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: importTypes,
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                if let family = store.importFont(from: url) {
                    message = "已导入并应用 \(family.title)"
                } else {
                    message = store.lastError ?? "字体导入失败"
                }
            case .failure(let error):
                message = "打开文件失败：\(error.localizedDescription)"
            }
        }
        .dsToast($message, icon: "checkmark.circle.fill", bottom: DS.Metric.toastSheetBottom)
        // 待确认颜色是按旧模式背景算的对比度；深浅切换后作废，避免确认时写进另一模式。
        .compatOnChange(of: scheme) { _ in pendingLowContrast = nil }
    }

    private func fontRow(title: String, subtitle: String, id: String?) -> some View {
        let active = store.selectedID == id
        return Button {
            guard !active else { return }
            DS.tick()
            store.select(id)
            message = "已切换到 \(title)"
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .dsFont(15, .medium, relativeTo: .subheadline)
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    Text(subtitle)
                        .dsFont(11, relativeTo: .caption2)
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if active {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.stv(18, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if id != nil {
                Button(role: .destructive) {
                    if let family = store.families.first(where: { $0.id == id }) {
                        store.remove(family)
                        message = "已移除 \(family.title)"
                    }
                } label: { Label("移除这个字体", systemImage: "trash") }
            }
        }
    }

    // MARK: 字体大小

    /// 快捷档位 + 滑块 + −/+ 步进 + 恢复默认；调整后全局即时生效。
    private var sizeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("字体大小")
                    .dsFont(15, .medium, role: .body)
                    .foregroundStyle(STVTheme.text)
                Spacer(minLength: 0)
                Text(text.percentTitle)
                    .dsFont(13, .semibold, relativeTo: .subheadline, role: .body)
                    .monospacedDigit()
                    .foregroundStyle(STVTheme.accentPrimary)
            }

            HStack(spacing: 8) {
                ForEach(AppTextStore.steps) { step in
                    let on = abs(text.scaleValue - step.value) < 0.001
                    Button {
                        DS.tick()
                        withAnimation(DS.select) { text.scaleValue = step.value }
                    } label: {
                        Text(step.title)
                            .dsFont(12, on ? .semibold : .regular, relativeTo: .caption, role: .button)
                            .foregroundStyle(on ? STVTheme.accentOnPrimary : STVTheme.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(on ? STVTheme.accentPrimary : STVTheme.glass, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("font.size.\(step.id)")
                }
            }

            HStack(spacing: 12) {
                stepButton("minus") { text.nudge(-1) }
                DSSlider(value: Binding(get: { Double(text.scaleValue) },
                                        set: { text.scaleValue = CGFloat($0) }),
                         range: Double(AppTextStore.minScale)...Double(AppTextStore.maxScale),
                         step: 0.01,
                         tint: STVTheme.accentPrimary)
                stepButton("plus") { text.nudge(1) }
            }

            HStack(spacing: 8) {
                Text("85% ～ 130%，全局即时生效")
                    .dsFont(11, relativeTo: .caption2, role: .body)
                    .foregroundStyle(STVTheme.tertiary)
                Spacer(minLength: 0)
                Button {
                    DS.tick()
                    withAnimation(DS.select) { text.reset() }
                } label: {
                    Text("恢复默认字号")
                        .dsFont(12, .semibold, relativeTo: .caption, role: .body)
                        .foregroundStyle(STVTheme.accentPrimary)
                }
                .buttonStyle(.plain)
                .disabled(text.isDefault)
                .opacity(text.isDefault ? 0.45 : 1)
                .accessibilityIdentifier("font.size.reset")
            }
        }
        .padding(14)
        .background(STVTheme.card, in: RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.stv(13, weight: .bold, role: .body))
                .foregroundStyle(STVTheme.secondary)
                .frame(width: 32, height: 32)
                .background(STVTheme.glass, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(symbol == "plus" ? "放大字号" : "缩小字号")
    }

    // MARK: 自定义字体颜色

    /// 字体颜色：系统取色器选色即生效，次级/三级文字按不透明度自动分层；可一键恢复主题默认。
    /// 与当前模式页面背景对比度 < 2.5:1 的颜色先拦截不落盘，强警告确认后才应用，避免一键让全站文字消失。
    /// 「局部字体设置」入口已移除（后续新版本再做）；AppFontRoleStore 数据结构与已存偏好保留不动。
    private var fontColorCard: some View {
        let isAuto = text.fontColorHex(for: scheme) == nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("字体颜色")
                    .dsFont(15, .medium, role: .body)
                    .foregroundStyle(STVTheme.text)
                Spacer(minLength: 0)
                Text(text.fontColorHex(for: scheme) ?? "跟随主题")
                    .dsFont(12, relativeTo: .caption, role: .body)
                    .monospacedDigit()
                    .foregroundStyle(STVTheme.tertiary)
            }
            HStack(spacing: 10) {
                Text("自定义取色")
                    .dsFont(14, .medium, role: .body)
                    .foregroundStyle(STVTheme.text)
                Spacer(minLength: 0)
                // 跟随主题时取色圆点显示的是主题默认色（近黑/近白），加「自动」标记免得看成已选自定义色。
                if isAuto {
                    Text("自动")
                        .dsFont(11, .semibold, relativeTo: .caption2, role: .body)
                        .foregroundStyle(STVTheme.accentPrimary)
                        .padding(.horizontal, DS.Space.sm).padding(.vertical, 2)
                        .background(STVTheme.accentSoft, in: Capsule())
                        .accessibilityHidden(true)
                }
                ColorPicker(selection: guardedFontColorBinding, supportsOpacity: false) {
                    EmptyView()
                }
                .labelsHidden()
                .accessibilityLabel(isAuto ? "自定义取色，当前跟随主题（自动）" : "自定义取色")
                .accessibilityIdentifier("font.color.picker")
                Button {
                    DS.tick()
                    pendingLowContrast = nil
                    text.resetFontColor(for: scheme)
                    message = "字体颜色已恢复跟随主题"
                } label: {
                    Text("恢复默认")
                        .dsFont(12, .semibold, relativeTo: .caption, role: .body)
                        .foregroundStyle(STVTheme.accentPrimary)
                }
                .buttonStyle(.plain)
                .disabled(isAuto && pendingLowContrast == nil)
                .opacity(isAuto && pendingLowContrast == nil ? 0.45 : 1)
                .accessibilityIdentifier("font.color.reset")
            }
            fontColorPreview
            if let pending = pendingLowContrast {
                lowContrastWarning(
                    ratio: pending.ratio,
                    swatch: pending.color,
                    text: "这个颜色与\(scheme == .dark ? "深色" : "浅色")背景的对比度只有 \(ratioTitle(pending.ratio))，应用后全站文字几乎看不见。尚未应用，确认后才会生效。"
                ) {
                    Button {
                        DS.tick()
                        text.fontColorBinding(for: scheme).wrappedValue = pending.color
                        pendingLowContrast = nil
                        message = "已应用该字体颜色"
                    } label: {
                        Text("仍然应用")
                            .dsFont(12, .semibold, relativeTo: .caption, role: .body)
                            .foregroundStyle(STVTheme.favorite)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("font.color.applyAnyway")
                    Button {
                        DS.tick()
                        pendingLowContrast = nil
                    } label: {
                        Text("取消")
                            .dsFont(12, .semibold, relativeTo: .caption, role: .body)
                            .foregroundStyle(STVTheme.accentPrimary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("font.color.cancelPending")
                }
            } else if !isAuto, let ratio = currentContrastRatio, ratio < Self.minContrastRatio {
                // 旧版本/备份还原带进来的低对比度颜色：给一条看得见的警告与逃生口。
                lowContrastWarning(
                    ratio: ratio,
                    swatch: effectiveFontColor,
                    text: "当前字体颜色与\(scheme == .dark ? "深色" : "浅色")背景的对比度只有 \(ratioTitle(ratio))，文字可能很难看清。"
                ) {
                    Button {
                        DS.tick()
                        text.resetFontColor(for: scheme)
                        message = "字体颜色已恢复跟随主题"
                    } label: {
                        Text("恢复跟随主题")
                            .dsFont(12, .semibold, relativeTo: .caption, role: .body)
                            .foregroundStyle(STVTheme.accentPrimary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("font.color.resetLowContrast")
                }
            }
            Text("只设置当前\(scheme == .dark ? "深色" : "浅色")模式的字体颜色，另一模式在对应外观下设置。主文字用所选颜色，说明文字自动按透明度分层。\(STVTheme.backgroundActive ? "已开启自定义背景时，实际效果还取决于背景图。" : "")")
                .dsFont(11, relativeTo: .caption2, role: .body)
                .foregroundStyle(STVTheme.tertiary)
        }
        .padding(14)
        .background(STVTheme.card, in: RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))
    }

    /// 低于此对比度（与当前模式页面背景）拦截确认；2.5:1 以下主文字已接近不可读。
    private static let minContrastRatio = 2.5

    /// 取色器绑定：对比度达标即时落盘（深浅各一份的原逻辑不变）；过低只记为待确认，不写 store。
    private var guardedFontColorBinding: Binding<Color> {
        Binding(
            get: { text.fontColorBinding(for: scheme).wrappedValue },
            set: { color in
                if let ratio = contrastRatio(of: color), ratio < Self.minContrastRatio {
                    pendingLowContrast = PendingFontColor(color: color, ratio: ratio, isDark: scheme == .dark)
                } else {
                    pendingLowContrast = nil
                    text.fontColorBinding(for: scheme).wrappedValue = color
                }
            }
        )
    }

    /// 当前实际生效的主文字色（待确认色优先预览，让用户确认前先看到效果）。
    private var effectiveFontColor: Color {
        if let pending = pendingLowContrast, pending.isDark == (scheme == .dark) {
            return pending.color
        }
        return text.fontColorBinding(for: scheme).wrappedValue
    }

    private var currentContrastRatio: Double? {
        contrastRatio(of: text.fontColorBinding(for: scheme).wrappedValue)
    }

    /// 三行层级示例：主/次/三级文字在当前模式页面背景上的实际效果（分层不透明度与 STVTheme 一致）。
    private var fontColorPreview: some View {
        let base = effectiveFontColor
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(pendingLowContrast == nil ? "效果预览" : "待确认颜色预览")
                    .dsFont(11, .semibold, relativeTo: .caption2, role: .body)
                    .foregroundStyle(STVTheme.tertiary)
                Spacer(minLength: 0)
                if text.fontColorHex(for: scheme) != nil || pendingLowContrast != nil,
                   let ratio = contrastRatio(of: base) {
                    Text("对比度 \(ratioTitle(ratio))")
                        .dsFont(11, relativeTo: .caption2, role: .body)
                        .monospacedDigit()
                        .foregroundStyle(ratio < 4.5 ? STVTheme.accentWarm : STVTheme.tertiary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("主文字 · 标题与正文")
                    .dsFont(15, .semibold, relativeTo: .subheadline, role: .body)
                    .foregroundStyle(base)
                Text("次级文字 · 说明与副标题")
                    .dsFont(13, relativeTo: .footnote, role: .body)
                    .foregroundStyle(base.opacity(0.72))
                Text("三级文字 · 时间与提示")
                    .dsFont(12, relativeTo: .caption, role: .body)
                    .foregroundStyle(base.opacity(0.5))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.Space.md).padding(.vertical, 10)
            .background(STVTheme.bgBase, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))
        }
    }

    /// 低对比度强警告行：文字/按钮不用 STVTheme 文字色（那正是可能看不见的颜色），改用固定可读的语义色。
    private func lowContrastWarning<Actions: View>(
        ratio: Double,
        swatch: Color,
        text warningText: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.stv(14, weight: .semibold, role: .body))
                    .foregroundStyle(STVTheme.accentWarm)
                    .accessibilityHidden(true)
                Circle()
                    .fill(swatch)
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(STVTheme.cardBorder, lineWidth: 0.7))
                    .accessibilityHidden(true)
                Text(warningText)
                    .dsFont(12, relativeTo: .caption, role: .body)
                    .foregroundStyle(STVTheme.accentWarm)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                Spacer(minLength: 0)
                actions()
            }
        }
        .padding(12)
        .background(STVTheme.warmSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .accessibilityIdentifier("font.color.lowContrastWarning")
    }

    private func ratioTitle(_ ratio: Double) -> String {
        String(format: "%.1f:1", ratio)
    }

    /// WCAG 对比度：所选颜色 vs 当前模式页面背景（STVTheme.bgBase 按当前深浅解析）。
    private func contrastRatio(of color: Color) -> Double? {
        let trait = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let background = UIColor(STVTheme.bgBase).resolvedColor(with: trait)
        guard let fg = Self.relativeLuminance(UIColor(color)),
              let bg = Self.relativeLuminance(background) else { return nil }
        let (hi, lo) = fg >= bg ? (fg, bg) : (bg, fg)
        return (hi + 0.05) / (lo + 0.05)
    }

    private static func relativeLuminance(_ color: UIColor) -> Double? {
        // 先转 sRGB：取色器的纯白/纯黑可能是灰度色空间，直接 getRed 会失败。
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil),
              let components = converted.components, components.count >= 3 else { return nil }
        func linear(_ c: CGFloat) -> Double {
            let v = min(max(Double(c), 0), 1)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(components[0]) + 0.7152 * linear(components[1]) + 0.0722 * linear(components[2])
    }

    private func pickFile() async {
        var types: [UTType] = []
        for ext in ["ttf", "otf", "ttc"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        types.append(.data)
        let urls = await SystemFilePicker.pick(types: types)
        guard let url = urls.first else { return }
        if let family = store.importFont(from: url) {
            message = "已导入并应用 \(family.title)"
        } else if let error = store.lastError {
            message = error
        }
    }
}

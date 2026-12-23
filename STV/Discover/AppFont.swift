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
        let fileName = "\(base)-\(abs(base.hashValue % 100000)).\(ext)"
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
        if !families.contains(where: { $0.id == family }) {
            families.append(entry)
            Self.saveFamilies(families)
        }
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
            if let roleFamily = AppTextStore.family(role: role) {
                return .custom(roleFamily, size: resolvedSize).weight(resolvedWeight)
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
    @Environment(\.colorScheme) private var scheme
    @State private var message: String?
    @State private var showImporter = false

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
            .background(STVTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))

            Button {
                DS.tick()
                showImporter = true
            } label: {
                HStack(spacing: 8) {
                    if store.isImporting {
                        ProgressView().tint(STVTheme.onAccent)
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
        .dsToast($message, icon: "checkmark.circle.fill", bottom: 12)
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
        .background(STVTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))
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
    /// 「局部字体设置」入口已移除（后续新版本再做）；AppFontRoleStore 数据结构与已存偏好保留不动。
    private var fontColorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                ColorPicker(selection: text.fontColorBinding(for: scheme), supportsOpacity: false) {
                    Text("自定义取色")
                        .dsFont(14, .medium, role: .body)
                        .foregroundStyle(STVTheme.text)
                }
                .accessibilityIdentifier("font.color.picker")
                Spacer(minLength: 0)
                Button {
                    DS.tick()
                    text.resetFontColor(for: scheme)
                    message = "字体颜色已恢复跟随主题"
                } label: {
                    Text("恢复默认")
                        .dsFont(12, .semibold, relativeTo: .caption, role: .body)
                        .foregroundStyle(STVTheme.accentPrimary)
                }
                .buttonStyle(.plain)
                .disabled(text.fontColorHex(for: scheme) == nil)
                .opacity(text.fontColorHex(for: scheme) == nil ? 0.45 : 1)
                .accessibilityIdentifier("font.color.reset")
            }
            Text("只设置当前\(scheme == .dark ? "深色" : "浅色")模式的字体颜色，另一模式在对应外观下设置。主文字用所选颜色，说明文字自动按透明度分层。")
                .dsFont(11, relativeTo: .caption2, role: .body)
                .foregroundStyle(STVTheme.tertiary)
        }
        .padding(14)
        .background(STVTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(STVTheme.cardBorder, lineWidth: 0.7))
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

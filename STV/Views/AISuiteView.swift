import SwiftUI
import UIKit

/// AI 工具：背景 / 徽章 / 主题配色 / 弹幕陪看 / 找剧推荐 / 剧情总结 / 字幕翻译 / 封面修复。
/// 与插件工厂、头像框共用自备 key；产出先预览，点应用才落到对应设置。
struct AISuiteView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var profile = LocalProfileStore.shared

    enum Tool: String, CaseIterable, Identifiable {
        case background = "AI 背景"
        case badge = "AI 徽章"
        case theme = "主题配色"
        case danmaku = "弹幕陪看"
        case recommend = "荐剧推荐"
        case summary = "剧情总结"
        case subtitle = "字幕翻译"
        case cover = "封面修复"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .background: return "photo.on.rectangle.angled"
            case .badge: return "medal"
            case .theme: return "paintpalette"
            case .danmaku: return "text.bubble"
            case .recommend: return "sparkles.tv"
            case .summary: return "text.book.closed"
            case .subtitle: return "captions.bubble"
            case .cover: return "photo.badge.checkmark"
            }
        }
    }

    @State private var tool: Tool

    /// 次级入口直达某个工具（如背景页「AI 生成」、高亮页「AI 配色」、徽章区「AI 设计」）。
    init(initialTool: Tool = .background) {
        _tool = State(initialValue: initialTool)
    }
    @State private var input = ""
    @State private var extra = ""
    @State private var busy = false
    @State private var error: String?
    @State private var output = ""
    @State private var image: UIImage?
    @State private var applied = false
    @State private var badge: AISuite.BadgeDesign?
    @State private var themeDesign: AISuite.ThemeDesign?
    @State private var danmaku: [AISuite.DanmakuLine] = []
    @State private var recs: [AISuite.Recommendation] = []
    @State private var searchKeyword: String?
    @State private var toast: String?

    var body: some View {
        DSFormPage(title: "AI 工具", onClose: { dismiss() }) {
            DSSection {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DS.Space.sm) {
                        ForEach(Tool.allCases) { t in
                            Button {
                                DS.tick()
                                tool = t; reset()
                            } label: {
                                Label(t.rawValue, systemImage: t.icon)
                            }
                            .buttonStyle(ToneChipStyle(on: tool == t, small: true))
                        }
                    }
                    .padding(.horizontal, DS.Space.page)
                }
                .padding(.top, DS.Space.s14)
                Text(hint).font(.stv(11)).foregroundStyle(STVTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .dsRow(vertical: DS.Space.sm)
            }

            DSSection(inputTitle) {
                DSTextEditor(placeholder: inputPlaceholder, text: $input)
                    .frame(minHeight: tool == .subtitle ? 140 : 56)
                    .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                if tool == .summary || tool == .danmaku {
                    DSTextEditor(placeholder: tool == .summary ? "简介/剧情文本（可空）" : "集数，如 第3集（可空）",
                                 text: $extra)
                        .frame(minHeight: 56)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                }
                if tool == .subtitle {
                    DSTextField("目标语言，如 简体中文", text: $extra)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                }
                if tool == .cover {
                    DSTextField("封面风格（可空）", text: $extra)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                }
            }

            DSActionRow(title: busy ? "生成中…" : "AI 生成", busy: busy) { run() }

            resultSection

            DSSection("模型接口", footer: "key 只存本机钥匙串；背景/封面用生图模型，都在「AI 接口设置」一处填。") {
                AIInterfaceEntryRow()
            }
        }
        // 错误/成功走 Toast，不再内联红绿字（收敛批3）。
        .compatOnChange(of: error) { err in
            if let err { toast = err; error = nil }
        }
        .dsToast($toast)
        .sheet(item: Binding(
            get: { searchKeyword.map { AISearchKeyword(keyword: $0) } },
            set: { searchKeyword = $0?.keyword }
        )) { box in
            NavigationStack {
                GlobalSearchView(initialQuery: box.keyword)
                    .routes()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { searchKeyword = nil }
                        }
                    }
            }
        }
    }

    private var hint: String {
        switch tool {
        case .background: return "生成竖版壁纸并设为背景（深浅共用、自动开启）。"
        case .badge: return "设计会员徽章文案/图标/颜色，应用到资料卡头像旁。"
        case .theme: return "按氛围配高亮色+深浅色+手绘金，一键应用。"
        case .danmaku: return "按剧名生成陪看弹幕（时间轴预览，可复制）。"
        case .recommend: return "按口味推荐，点一部直达全局搜索。"
        case .summary: return "剧名+简介（可空）生成剧情总结。"
        case .subtitle: return "粘贴 SRT 字幕，时间轴本地保留只译文本（≤200 条）。"
        case .cover: return "按剧名 AI 重绘竖版封面，可保存到相册。"
        }
    }

    private var inputTitle: String {
        switch tool {
        case .background, .badge, .theme: return "风格 / 氛围"
        case .danmaku, .summary, .cover: return "剧名"
        case .recommend: return "口味"
        case .subtitle: return "SRT 字幕"
        }
    }

    private var inputPlaceholder: String {
        switch tool {
        case .background: return "如：樱花夜空，梦幻粉紫"
        case .badge: return "如：黑金高级感"
        case .theme: return "如：薄荷绿清爽夏天"
        case .danmaku, .summary, .cover: return "剧名"
        case .recommend: return "如：甜宠逆袭，节奏快，不要虐"
        case .subtitle: return "粘贴 SRT 内容"
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        if let image {
            DSSection("预览") {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxHeight: 320).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    .padding(DS.Space.page)
            }
            if !applied && tool == .background {
                DSActionRow(title: "设为背景") {
                    AppBackgroundStore.shared.setImage(image, scheme: .dark, shared: true)
                    AppBackgroundStore.shared.enabled = true
                    applied = true
                    toast = "已设为背景"
                }
            } else if !applied && tool == .cover {
                DSActionRow(title: "保存到相册") {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    applied = true
                    toast = "已保存到相册"
                }
            }
        }
        if let badge {
            DSSection("徽章设计") {
                HStack(spacing: DS.Space.s10) {
                    MemberStatusPill(text: badge.text, icon: badge.icon, color: badge.color)
                    Text(badge.reason).font(.stv(12)).foregroundStyle(STVTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .dsRow(vertical: DS.Space.s14)
            }
            if !applied {
                DSActionRow(title: "应用徽章") {
                    profile.memberText = badge.text
                    profile.memberIcon = badge.icon
                    profile.memberColor = badge.color
                    profile.memberEnabled = true
                    applied = true
                    toast = "已应用到资料卡"
                }
            }
        }
        if let themeDesign {
            DSSection("主题设计") {
                DSRow("名称", value: themeDesign.name)
                DSRow("高亮色", value: themeDesign.accentHex)
                DSRow("深浅色", value: themeDesign.appearance.title)
                DSRow("手绘金", value: themeDesign.doodleGold ? "开" : "关")
                if !themeDesign.reason.isEmpty {
                    Text(themeDesign.reason).font(.stv(12)).foregroundStyle(STVTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .dsRow(vertical: DS.Space.sm)
                }
            }
            if !applied {
                DSActionRow(title: "应用主题") {
                    AppThemeStore.shared.setDoodleGold(themeDesign.doodleGold)
                    AppThemeStore.shared.appearance = themeDesign.appearance
                    AppAccentStore.shared.selectCustom(themeDesign.accentHex)
                    applied = true
                    toast = "已应用主题"
                }
            }
        }
        if !danmaku.isEmpty {
            DSSection("陪看弹幕（\(danmaku.count) 条）") {
                ForEach(danmaku.prefix(30)) { line in
                    HStack(spacing: DS.Space.s10) {
                        Text(String(format: "%02d:%02d", line.time / 60, line.time % 60))
                            .font(.stv(11)).foregroundStyle(STVTheme.secondary).monospacedDigit()
                        Text(line.text).font(.stv(13)).foregroundStyle(STVTheme.text)
                    }
                    .dsRow(vertical: DS.Space.sm)
                }
            }
            DSActionRow(title: "复制全部弹幕") {
                UIPasteboard.general.string = danmaku
                    .map { "[\(String(format: "%02d:%02d", $0.time / 60, $0.time % 60))] \($0.text)" }
                    .joined(separator: "\n")
                applied = true
                toast = "已复制"
            }
        }
        if !recs.isEmpty {
            DSSection("推荐", footer: "点一部直达全局搜索。") {
                ForEach(recs) { rec in
                    Button {
                        DS.tick()
                        searchKeyword = rec.keyword
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.title).font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.text)
                            Text(rec.reason).font(.stv(12)).foregroundStyle(STVTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .dsRow(vertical: DS.Space.s10)
                    }
                    .buttonStyle(DSRowPress())
                }
            }
        }
        if !output.isEmpty {
            DSSection(tool == .subtitle ? "译文" : "结果") {
                Text(output).font(.stv(13)).foregroundStyle(STVTheme.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .dsRow(vertical: DS.Space.s14)
            }
            DSActionRow(title: "复制") {
                UIPasteboard.general.string = output
                applied = true
                toast = "已复制"
            }
        }
    }

    private func reset() {
        error = nil; output = ""; image = nil; applied = false
        badge = nil; themeDesign = nil; danmaku = []; recs = []
    }

    private func run() {
        let config = AIPluginFactory.Config.load()
        busy = true; reset()
        let tool = tool, input = input, extra = extra
        Task {
            do {
                switch tool {
                case .background:
                    image = try await AISuite.generateBackground(config: config, style: input)
                case .badge:
                    badge = try await AISuite.designBadge(config: config, style: input)
                case .theme:
                    themeDesign = try await AISuite.designTheme(config: config, mood: input)
                case .danmaku:
                    danmaku = try await AISuite.companionDanmaku(config: config, title: input,
                                                                 episode: extra, minutes: 45)
                case .recommend:
                    recs = try await AISuite.recommend(config: config, taste: input)
                case .summary:
                    output = try await AISuite.summarize(config: config, title: input, synopsis: extra)
                case .subtitle:
                    output = try await AISuite.translateSubtitles(
                        config: config, srt: input,
                        target: extra.isEmpty ? "简体中文" : extra)
                case .cover:
                    image = try await AISuite.repairCover(config: config, title: input, style: extra)
                }
            } catch {
                self.error = userMessage(error)
            }
            busy = false
        }
    }
}

private struct AISearchKeyword: Identifiable { let keyword: String; var id: String { keyword } }

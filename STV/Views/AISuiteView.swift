import SwiftUI
import UIKit

/// AI 全套：背景 / 徽章 / 主题配色 / 弹幕陪看 / 找剧推荐 / 剧情总结 / 字幕翻译 / 封面修复。
/// 与插件工厂、头像框共用自备 key；产出先预览，点应用才落到对应设置。
struct AISuiteView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var profile = LocalProfileStore.shared

    enum Tool: String, CaseIterable, Identifiable {
        case background = "AI 背景"
        case badge = "AI 徽章"
        case theme = "主题配色"
        case danmaku = "弹幕陪看"
        case recommend = "找剧推荐"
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

    @State private var tool: Tool = .background
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Tool.allCases) { t in
                                Button {
                                    tool = t; reset()
                                } label: {
                                    Label(t.rawValue, systemImage: t.icon).font(.stv(12))
                                }
                                .buttonStyle(.bordered)
                                .tint(tool == t ? .accentColor : .secondary)
                            }
                        }
                    }
                    Text(hint).font(.stv(11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section(inputTitle) {
                    TextField(inputPlaceholder, text: $input, axis: .vertical)
                        .lineLimit(1...6)
                    if tool == .summary || tool == .danmaku {
                        TextField(tool == .summary ? "简介/剧情文本（可空）" : "集数，如 第3集（可空）",
                                  text: $extra, axis: .vertical)
                            .lineLimit(1...6)
                    }
                    if tool == .subtitle {
                        TextField("目标语言，如 简体中文", text: $extra)
                    }
                    if tool == .cover {
                        TextField("封面风格（可空）", text: $extra)
                    }
                }

                Section {
                    Button {
                        run()
                    } label: {
                        HStack {
                            if busy { ProgressView() }
                            Text(busy ? "生成中…" : "AI 生成")
                        }
                    }
                    .disabled(busy)
                }

                resultSection

                Section {
                    TextField("接口地址（OpenAI 兼容）", text: $baseURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("文本模型名", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("你的 API key（全套共用）", text: $apiKey)
                } header: {
                    Text("模型接口（自备 key）")
                } footer: {
                    Text("key 只存本机钥匙串；背景/封面用生图模型（在 AI 头像框页设置）。")
                }

                if let error {
                    Section { Text(error).font(.stv(13)).foregroundStyle(.red) }
                }
            }
            .navigationTitle("AI 全套")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .onAppear {
                let c = AIPluginFactory.Config.load()
                baseURL = c.baseURL; model = c.model; apiKey = c.apiKey
            }
        }
    }

    private var hint: String {
        switch tool {
        case .background: return "生成竖版壁纸并设为自定义背景（深浅共用、自动开启）。"
        case .badge: return "设计会员徽章文案/图标/颜色，应用到资料卡头像旁。"
        case .theme: return "按氛围配高亮色+深浅色+手绘金，一键应用。"
        case .danmaku: return "按剧名生成陪看弹幕（时间轴预览，可复制）。"
        case .recommend: return "按口味推荐，点剧名复制搜索词去找剧搜。"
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
            Section("预览") {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxHeight: 320).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                if applied {
                    Label("已应用", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if tool == .background {
                    Button("设为自定义背景") {
                        AppBackgroundStore.shared.setImage(image, scheme: .dark, shared: true)
                        AppBackgroundStore.shared.enabled = true
                        applied = true
                    }
                } else if tool == .cover {
                    Button("保存到相册") {
                        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                        applied = true
                    }
                }
            }
        }
        if let badge {
            Section("徽章设计") {
                HStack(spacing: 10) {
                    MemberStatusPill(text: badge.text, icon: badge.icon, color: badge.color)
                    Text(badge.reason).font(.stv(12)).foregroundStyle(.secondary)
                }
                if applied {
                    Label("已应用到资料卡", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("应用徽章") {
                        profile.memberText = badge.text
                        profile.memberIcon = badge.icon
                        profile.memberColor = badge.color
                        profile.memberEnabled = true
                        applied = true
                    }
                }
            }
        }
        if let themeDesign {
            Section("主题设计") {
                LabeledContent("名称", value: themeDesign.name)
                LabeledContent("高亮色", value: themeDesign.accentHex)
                LabeledContent("深浅色", value: themeDesign.appearance.title)
                LabeledContent("手绘金", value: themeDesign.doodleGold ? "开" : "关")
                if !themeDesign.reason.isEmpty {
                    Text(themeDesign.reason).font(.stv(12)).foregroundStyle(.secondary)
                }
                if applied {
                    Label("已应用主题", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("应用主题") {
                        AppThemeStore.shared.setDoodleGold(themeDesign.doodleGold)
                        AppThemeStore.shared.appearance = themeDesign.appearance
                        AppAccentStore.shared.selectCustom(themeDesign.accentHex)
                        applied = true
                    }
                }
            }
        }
        if !danmaku.isEmpty {
            Section("陪看弹幕（\(danmaku.count) 条）") {
                ForEach(danmaku.prefix(30)) { line in
                    HStack {
                        Text(String(format: "%02d:%02d", line.time / 60, line.time % 60))
                            .font(.stv(11)).foregroundStyle(.secondary).monospacedDigit()
                        Text(line.text).font(.stv(13))
                    }
                }
                Button("复制全部弹幕") {
                    UIPasteboard.general.string = danmaku
                        .map { "[\(String(format: "%02d:%02d", $0.time / 60, $0.time % 60))] \($0.text)" }
                        .joined(separator: "\n")
                    applied = true
                }
            }
        }
        if !recs.isEmpty {
            Section("推荐") {
                ForEach(recs) { rec in
                    Button {
                        UIPasteboard.general.string = rec.keyword
                        applied = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.title).font(.stv(14, weight: .semibold)).foregroundStyle(.primary)
                            Text(rec.reason).font(.stv(12)).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("点一部复制搜索词，去找剧粘贴搜索。").font(.stv(11)).foregroundStyle(.secondary)
            }
        }
        if !output.isEmpty {
            Section(tool == .subtitle ? "译文" : "结果") {
                Text(output).font(.stv(13)).textSelection(.enabled)
                Button("复制") {
                    UIPasteboard.general.string = output
                    applied = true
                }
            }
        }
    }

    private func reset() {
        error = nil; output = ""; image = nil; applied = false
        badge = nil; themeDesign = nil; danmaku = []; recs = []
    }

    private func run() {
        let config = AIPluginFactory.Config(baseURL: baseURL, model: model, apiKey: apiKey)
        config.save()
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
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            busy = false
        }
    }
}

import SwiftUI

/// AI 帮做头像框（头像页的次级页，收敛批5）：描述风格 → 按草稿当前形状生成 →
/// 本地镂空 / 裁角适配 → 预览 → 「用这个头像框」回填头像草稿（完成才落盘，取消不丢旧框）。
/// 接口 / 生图模型 / key 不再在本页填，统一在「我的 → AI → AI 接口设置」。
struct AIAvatarFrameView: View {
    /// 头像草稿当前形状（生成与预览都按它适配，不读已保存形状）。
    var shape: AvatarShape
    /// 头像草稿当前裁剪图（无图时预览用默认头像）。
    var previewImage: UIImage?
    /// 生成结果回填草稿（PNG 数据），由头像页暂存。
    var onGenerated: (Data) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var profile = LocalProfileStore.shared

    @State private var style = "金色皇冠与星星，手绘蜡笔描边"
    @State private var busy = false
    @State private var error: String?
    @State private var generated: Data?
    @State private var toast: String?

    private let presets = ["金色皇冠与星星，手绘蜡笔描边", "粉色樱花花瓣", "星空月亮与星芒",
                           "火焰纹样", "彩虹渐变光环", "薄荷绿藤蔓叶子"]

    private var hasKey: Bool {
        !AIPluginFactory.Config.load().apiKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        AppModalContainer(
            title: "AI 头像框",
            cancelTitle: "取消",
            confirmTitle: nil,
            onCancel: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                DSSection {
                    HStack(spacing: DS.Space.s14) {
                        // 预览：草稿头像居中 80% + 生成框整图叠上（与正式显示同几何）
                        ZStack {
                            if let previewImage {
                                AvatarTile(image: previewImage, shape: shape, frame: .none, size: 64)
                            } else {
                                // 草稿无图（或已移除照片）：默认首字，不回读已保存头像。
                                LinearGradient(colors: AvatarView.defaultGradient(for: profile.nickname),
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
                                    .frame(width: 64, height: 64)
                                    .overlay(Text(String(profile.nickname.prefix(1)))
                                        .font(.stv(26, weight: .heavy))
                                        .foregroundStyle(.white))
                                    .clipShape(AvatarMaskShape(kind: shape))
                            }
                            if let generated, let img = UIImage(data: generated) {
                                Image(uiImage: img).resizable().scaledToFill()
                                    .frame(width: 80, height: 80)
                                    .clipShape(AvatarFrameClipShape(kind: shape))
                            }
                        }
                        .frame(width: 80, height: 80)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前形状：\(shape.title)")
                                .font(.stv(14, weight: .semibold))
                                .foregroundStyle(STVTheme.text)
                            Text("AI 按这个形状生成框图，本地自动镂空中间 80% 头像区并裁掉四角，尺寸统一 1024×1024 透明 PNG。")
                                .font(.stv(11)).foregroundStyle(STVTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .dsRow(vertical: DS.Space.s14)
                }

                DSSection("想要什么样") {
                    DSTextEditor(placeholder: "描述风格，如：金色皇冠与星星", text: $style)
                        .frame(minHeight: 64)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: DS.Space.sm) {
                            ForEach(presets, id: \.self) { p in
                                Button { DS.tick(); style = p } label: { Text(p) }
                                    .buttonStyle(ToneChipStyle(on: style == p, small: true))
                            }
                        }
                        .padding(.horizontal, DS.Space.page)
                    }
                    .padding(.vertical, DS.Space.sm)
                }

                if !hasKey {
                    Text("还没填 API key：先去「我的 → AI → AI 接口设置」填接口地址、生图模型和 key，再回来生成。")
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.accentWarm)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, DS.Space.page)
                }

                DSActionRow(title: busy ? "生成中…" : (generated == nil ? "AI 生成头像框" : "重新生成"),
                            busy: busy) { generate() }

                if let generated {
                    DSActionRow(title: "用这个头像框") {
                        DS.tick()
                        onGenerated(generated)
                        dismiss()
                    }
                    Text("用上后先暂存在头像草稿里，点头像页「完成」才保存；取消头像编辑旧框不丢。")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                        .padding(.horizontal, DS.Space.page)
                }
            }
            .padding(.top, 14)
        }
        .presentationDetents([.fraction(0.8), .large])
        .presentationDragIndicator(.hidden)
        .compatOnChange(of: error) { err in
            if let err { toast = err; error = nil }
        }
        .dsToast($toast)
    }

    private func generate() {
        let config = AIPluginFactory.Config.load()
        busy = true; error = nil
        let shape = shape
        Task {
            do {
                generated = try await AIAvatarFrame.generate(config: config, style: style, shape: shape)
            } catch {
                self.error = userMessage(error)
            }
            busy = false
        }
    }
}

/// AI 各页共用的接口入口行（收敛批7）：只显示状态，点按打开「AI 接口设置」，
/// 聊天 / 工具 / 插件工厂不再各填一份接口地址 / 模型 / key。
struct AIInterfaceEntryRow: View {
    @State private var showSettings = false
    @State private var summary = ""

    var body: some View {
        DSRow("AI 接口设置", icon: "key",
              subtitle: summary.isEmpty ? "接口地址 / 模型 / key，全套共用一处填" : summary,
              chevron: true) {
            showSettings = true
        }
        .accessibilityIdentifier("ai.interface.entry")
        .sheet(isPresented: $showSettings) {
            AIInterfaceSettingsView()
        }
        .onAppear { refresh() }
        .compatOnChange(of: showSettings) { open in
            if !open { refresh() }
        }
    }

    private func refresh() {
        let c = AIPluginFactory.Config.load()
        let hasKey = !c.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        summary = hasKey ? "已配置 · \(c.model)" : "还没填 key，点此配置"
    }
}

/// AI 接口设置（收敛批5）：接口地址 / 文本模型 / 生图模型 / key 一处填，
/// AI 聊天 / AI 工具 / 插件工厂 / 头像框 / 背景生成共用同一份配置。
/// 草稿制：取消不保存，完成才落盘（key 只存本机钥匙串）。
struct AIInterfaceSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL = ""
    @State private var model = ""
    @State private var imageModel = ""
    @State private var apiKey = ""
    @State private var loaded = false
    var body: some View {
        AppModalContainer(
            title: "AI 接口设置",
            onCancel: { dismiss() },
            onConfirm: { save() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                DSSection("模型接口（自备 key）",
                          footer: "key 只存本机钥匙串，只发给上面这个接口地址，不进备份、不进日志。文本模型供聊天 / 工具 / 插件工厂用，生图模型供头像框 / 背景 / 封面用。") {
                    DSTextField("接口地址（OpenAI 兼容）", text: $baseURL, mono: true)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                    DSTextField("文本模型名", text: $model, mono: true)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                    DSTextField("生图模型，如 gpt-image-1", text: $imageModel, mono: true)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                    DSTextField("你的 API key（全套共用）", text: $apiKey, secure: true)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                }
            }
            .padding(.top, 14)
        }
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let c = AIPluginFactory.Config.load()
            baseURL = c.baseURL; model = c.model; apiKey = c.apiKey
            imageModel = AIAvatarFrame.imageModel
        }
    }

    private func save() {
        AIPluginFactory.Config(baseURL: baseURL, model: model, apiKey: apiKey).save()
        AIAvatarFrame.imageModel = imageModel
        DS.tick()
        dismiss()
    }
}

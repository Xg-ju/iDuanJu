import SwiftUI

/// AI 帮做头像框：描述风格 → 按当前头像形状生成 → 本地镂空/裁角适配 → 预览 → 套用上传。
/// key 与 AI 插件工厂共用（自备、只存钥匙串）；生图模型单独填。
struct AIAvatarFrameView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var profile = LocalProfileStore.shared

    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var imageModel = ""
    @State private var style = "金色皇冠与星星，手绘蜡笔描边"
    @State private var busy = false
    @State private var error: String?
    @State private var generated: Data?
    @State private var applied = false

    private let presets = ["金色皇冠与星星，手绘蜡笔描边", "粉色樱花花瓣", "星空月亮与星芒",
                           "火焰纹样", "彩虹渐变光环", "薄荷绿藤蔓叶子"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        // 预览：真实头像居中 80% + 生成框整图叠上（与正式显示同几何）
                        ZStack {
                            AvatarView(size: 64, shapeOverride: profile.avatarShape,
                                       frameOverride: .none)
                            if let generated, let img = UIImage(data: generated) {
                                Image(uiImage: img).resizable().scaledToFill()
                                    .frame(width: 80, height: 80)
                                    .clipShape(AvatarFrameClipShape(kind: profile.avatarShape))
                            }
                        }
                        .frame(width: 80, height: 80)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前形状：\(profile.avatarShape.title)")
                                .font(.stv(14, weight: .semibold))
                            Text("AI 按这个形状生成框图，本地自动镂空中间 80% 头像区并裁掉四角，尺寸统一 1024×1024 透明 PNG。")
                                .font(.stv(11)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Section("想要什么样") {
                    TextField("描述风格，如：金色皇冠与星星", text: $style, axis: .vertical)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(presets, id: \.self) { p in
                                Button(p) { style = p }
                                    .font(.stv(12))
                                    .buttonStyle(.bordered)
                                    .tint(style == p ? .accentColor : .secondary)
                            }
                        }
                    }
                }

                Section {
                    TextField("接口地址（OpenAI 兼容）", text: $baseURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("生图模型，如 gpt-image-1", text: $imageModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("你的 API key（与插件工厂共用）", text: $apiKey)
                } header: {
                    Text("模型接口（自备 key）")
                } footer: {
                    Text("key 只存本机钥匙串，只发给上面这个接口。")
                }

                Section {
                    Button {
                        generate()
                    } label: {
                        HStack {
                            if busy { ProgressView() }
                            Text(busy ? "生成中…" : (generated == nil ? "AI 生成头像框" : "重新生成"))
                        }
                    }
                    .disabled(busy)

                    if let generated {
                        if applied {
                            Label("已套用，去资料卡看看", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Button("套用这个头像框") { apply(generated) }
                        }
                    }
                }

                if let error {
                    Section { Text(error).font(.stv(13)).foregroundStyle(.red) }
                }
            }
            .navigationTitle("AI 头像框")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                let c = AIPluginFactory.Config.load()
                baseURL = c.baseURL; apiKey = c.apiKey
                imageModel = AIAvatarFrame.imageModel
            }
        }
    }

    private func generate() {
        var config = AIPluginFactory.Config.load()
        config.baseURL = baseURL; config.apiKey = apiKey
        config.save()
        AIAvatarFrame.imageModel = imageModel
        busy = true; error = nil; applied = false
        let shape = profile.avatarShape
        Task {
            do {
                generated = try await AIAvatarFrame.generate(config: config, style: style, shape: shape)
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            busy = false
        }
    }

    private func apply(_ data: Data) {
        if let err = profile.setCustomFrame(data: data) {
            error = err
        } else {
            applied = true
        }
    }
}

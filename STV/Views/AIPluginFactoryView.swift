import SwiftUI

/// AI 插件工厂：填自己的 key + 站点网址，生成 → 冒烟 → 自修 → 确认安装。
/// key 只存钥匙串；发给模型的只有脱敏结构样本；生成插件权限被宿主锁定（见 AIPluginFactory）。
struct AIPluginFactoryView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var targetURL = ""
    @State private var name = ""
    @State private var type: PluginType = .video
    @State private var adult = false

    @State private var busy = false
    @State private var log: [String] = []
    @State private var result: AIPluginFactory.Result?
    @State private var error: String?
    @State private var installed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("接口地址（OpenAI 兼容）", text: $baseURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("模型名，如 gpt-4o-mini", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("你的 API key（只存本机钥匙串）", text: $apiKey)
                } header: {
                    Text("模型接口（自备 key）")
                } footer: {
                    Text("key 只发给上面这个接口地址，不进备份、不进日志。发给模型的只有目标页的脱敏结构样本（去脚本、抹 token），不带任何 Cookie。")
                }

                Section("目标站点") {
                    TextField("站点网址 https://…", text: $targetURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("插件名（可空）", text: $name)
                    Picker("类型", selection: $type) {
                        ForEach(PluginType.allCases, id: \.self) { t in
                            Text(t.label).tag(t)
                        }
                    }
                    Toggle("成人内容", isOn: $adult)
                }

                Section {
                    Button {
                        generate()
                    } label: {
                        HStack {
                            if busy { ProgressView() }
                            Text(busy ? "生成中…" : "生成插件")
                        }
                    }
                    .disabled(busy)
                } footer: {
                    Text("流程：抓页面 → 脱敏 → 模型生成 → 权限锁定（只许目标站同域，关登录/存储/CF）→ 真跑 home/search/detail 冒烟 → 失败自动把错误喂回模型修，最多 3 轮。")
                }

                if !log.isEmpty {
                    Section("进度") {
                        ForEach(Array(log.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.stv(12)).foregroundStyle(.secondary)
                        }
                    }
                }

                if let error {
                    Section {
                        Text(error).font(.stv(13)).foregroundStyle(.red)
                    }
                }

                if let result {
                    Section("生成结果（第 \(result.rounds) 轮通过）") {
                        LabeledContent("名称", value: result.pending.manifest.name)
                        LabeledContent("标识", value: result.pending.manifest.id)
                        LabeledContent("类型", value: result.pending.manifest.type.label)
                        LabeledContent("允许域名", value: result.pending.manifest.httpDomains.joined(separator: "、"))
                        LabeledContent("已实现", value: result.pending.exported.joined(separator: "、"))
                        if installed {
                            Label("已安装，去首页/找剧里找它", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Button("确认安装") { install(result) }
                        }
                    }
                }
            }
            .navigationTitle("AI 插件工厂")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                let c = AIPluginFactory.Config.load()
                baseURL = c.baseURL; model = c.model; apiKey = c.apiKey
            }
        }
    }

    private func generate() {
        let config = AIPluginFactory.Config(baseURL: baseURL, model: model, apiKey: apiKey)
        config.save()
        busy = true; error = nil; result = nil; installed = false; log = []
        let request = AIPluginFactory.Request(targetURL: targetURL, name: name, type: type, adult: adult)
        Task {
            do {
                let r = try await AIPluginFactory.generate(config: config, request: request) { line in
                    log.append(line)
                }
                result = r
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            busy = false
        }
    }

    private func install(_ r: AIPluginFactory.Result) {
        do {
            try PluginStore.shared.commit(r.pending)
            installed = true
        } catch {
            self.error = "安装失败：\(error.localizedDescription)"
        }
    }
}

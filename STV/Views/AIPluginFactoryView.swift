import SwiftUI

/// AI 插件工厂：填自己的 key + 网址，生成 → 冒烟 → 自修 → 确认安装。
/// key 只存钥匙串；发给模型的只有脱敏结构样本；生成插件权限被宿主锁定（见 AIPluginFactory）。
struct AIPluginFactoryView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var targetURL = ""
    @State private var name = ""
    @State private var type: PluginType = .video
    @State private var adult = false

    @State private var busy = false
    @State private var log: [String] = []
    @State private var result: AIPluginFactory.Result?
    @State private var error: String?
    @State private var installed = false
    @State private var toast: String?

    var body: some View {
        DSFormPage(title: "AI 插件工厂", onClose: { dismiss() }) {
            DSSection("模型接口",
                      footer: "key 只发给「AI 接口设置」里的接口地址，不进备份、不进日志。发给模型的只有目标页的脱敏结构样本（去脚本、抹 token），不带任何 Cookie。") {
                AIInterfaceEntryRow()
            }

            DSSection("目标网址") {
                DSTextField("网址 https://…", text: $targetURL, mono: true)
                    .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                DSTextField("插件名（可空）", text: $name)
                    .padding(.horizontal, DS.Space.page).padding(.vertical, DS.Space.sm)
                DSPicker("类型", options: PluginType.allCases, selection: $type) { $0.label }
                DSToggleRow("成人内容", isOn: $adult)
            }

            VStack(alignment: .leading, spacing: DS.Space.sm) {
                DSActionRow(title: busy ? "生成中…" : "生成插件", busy: busy) { generate() }
                Text("流程：抓页面 → 脱敏 → 模型生成 → 权限锁定（只许目标站同域，关登录/存储/CF）→ 真跑 home/search/detail 冒烟 → 失败自动把错误喂回模型修，最多 3 轮。")
                    .font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !log.isEmpty {
                DSSection("进度") {
                    ForEach(Array(log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.stv(12)).foregroundStyle(STVTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .dsRow(vertical: DS.Space.sm)
                    }
                }
            }

            if let result {
                DSSection("生成结果（第 \(result.rounds) 轮通过）") {
                    DSRow("名称", value: result.pending.manifest.name)
                    DSRow("标识", value: result.pending.manifest.id)
                    DSRow("类型", value: result.pending.manifest.type.label)
                    DSRow("允许域名", value: result.pending.manifest.httpDomains.joined(separator: "、"))
                    DSRow("已实现", value: result.pending.exported.joined(separator: "、"))
                }
                if !installed {
                    DSActionRow(title: "确认安装") { install(result) }
                }
            }
        }
        .compatOnChange(of: error) { err in
            if let err { toast = err; error = nil }
        }
        .compatOnChange(of: installed) { on in
            if on { toast = "已安装，去首页/分类里找它" }
        }
        .dsToast($toast)
    }

    private func generate() {
        let config = AIPluginFactory.Config.load()
        busy = true; error = nil; result = nil; installed = false; log = []
        let request = AIPluginFactory.Request(targetURL: targetURL, name: name, type: type, adult: adult)
        Task {
            do {
                let r = try await AIPluginFactory.generate(config: config, request: request) { line in
                    log.append(line)
                }
                result = r
            } catch {
                self.error = userMessage(error)
            }
            busy = false
        }
    }

    private func install(_ r: AIPluginFactory.Result) {
        do {
            try PluginStore.shared.commit(r.pending)
            installed = true
        } catch {
            self.error = "安装失败：\(userMessage(error))"
        }
    }
}

import SwiftUI
import PhotosUI
import UIKit

/// AI 聊天页：可命名人格、多会话、记忆、图片理解、工具找剧、语音说话/输入。
/// 入口在「我的 → 自定义外观」与 AI 全套并列（共用自备 key）。
struct AIChatView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AIChatStore.shared
    @ObservedObject private var speaker = AIChatSpeaker.shared
    @StateObject private var dictation = AIChatDictation()

    @State private var input = ""
    @State private var pendingImage: UIImage?
    @State private var pickerItem: PhotosPickerItem?
    @State private var showSessions = false
    @State private var showSettings = false
    @State private var searchSheetKeyword: String?
    @FocusState private var inputFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messageList
                if let status = store.statusText {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(status).font(.stv(12)).foregroundStyle(STVTheme.secondary)
                        Spacer()
                        Button("停止") { store.stopSending() }.font(.stv(12))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                }
                if let err = dictation.errorText {
                    Text(err).font(.stv(12)).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 4)
                }
                composer
            }
            .navigationTitle(store.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { speaker.stop(); dictation.stop(); dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { showSessions = true } label: {
                        Image(systemName: "bubble.left.and.bubble.right")
                    }
                    .accessibilityLabel("会话列表")
                    Button { store.newSession() } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("新对话")
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("AI 设置")
                }
            }
            .sheet(isPresented: $showSessions) { AIChatSessionsView() }
            .sheet(isPresented: $showSettings) { AIChatSettingsView() }
            .sheet(item: Binding(
                get: { searchSheetKeyword.map { KeywordBox(keyword: $0) } },
                set: { searchSheetKeyword = $0?.keyword }
            )) { box in
                NavigationStack {
                    GlobalSearchView(initialQuery: box.keyword)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { searchSheetKeyword = nil }
                            }
                        }
                }
            }
            .onChange(of: pickerItem) { item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        pendingImage = image
                    }
                    pickerItem = nil
                }
            }
            .onChange(of: dictation.transcript) { text in
                if dictation.listening { input = text }
            }
            .onDisappear { dictation.stop() }
        }
    }

    private struct KeywordBox: Identifiable {
        var keyword: String
        var id: String { keyword }
    }

    // MARK: 消息列表

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let cur = store.current, cur.messages.isEmpty {
                        emptyState
                    }
                    ForEach(store.current?.messages ?? []) { msg in
                        bubble(msg).id(msg.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .onChange(of: store.current?.messages.count) { _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            avatar(size: 64)
            Text("我是\(store.displayName)").font(.stv(20, weight: .semibold))
                .foregroundStyle(STVTheme.text)
            Text("陪你聊天、找剧、记喜好。\n可以打字、按住麦克风说话，或发张图给我看。")
                .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 8) {
                ForEach(["推荐一部节奏快的甜宠短剧", "记住我喜欢悬疑反转的剧",
                         "我最近在看什么？", "讲个追剧的冷笑话"], id: \.self) { tip in
                    Button(tip) { input = tip; send() }
                        .font(.stv(13))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(STVTheme.elevated, in: Capsule())
                        .foregroundStyle(STVTheme.text)
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private func avatar(size: CGFloat) -> some View {
        ZStack {
            Circle().fill(STVTheme.accentSoft)
            Image(systemName: store.avatarSymbol)
                .font(.system(size: size * 0.44))
                .foregroundStyle(STVTheme.accent)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func bubble(_ msg: AIChatMessage) -> some View {
        switch msg.role {
        case .toolNote:
            Text(msg.text)
                .font(.stv(11)).foregroundStyle(STVTheme.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        case .user:
            HStack(alignment: .bottom, spacing: 8) {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if let file = msg.imageFile, let image = AIChatStore.loadImage(file) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(maxWidth: 220, maxHeight: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    Text(msg.text).font(.stv(15)).foregroundStyle(.white)
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .background(STVTheme.accent,
                                    in: RoundedRectangle(cornerRadius: 17))
                        .textSelection(.enabled)
                }
            }
        case .assistant:
            HStack(alignment: .top, spacing: 8) {
                avatar(size: 32)
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.displayName).font(.stv(11, weight: .semibold))
                        .foregroundStyle(STVTheme.secondary)
                    Text(Self.markdown(msg.text)).font(.stv(15))
                        .foregroundStyle(STVTheme.text)
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .background(STVTheme.elevated,
                                    in: RoundedRectangle(cornerRadius: 17))
                        .textSelection(.enabled)
                    if let cards = msg.searchCards, !cards.isEmpty {
                        searchCards(cards, keyword: msg.searchKeyword)
                    }
                    HStack(spacing: 16) {
                        Button {
                            if speaker.speakingID == msg.id {
                                speaker.stop()
                            } else {
                                speaker.speak(msg.text, store: store, messageID: msg.id)
                            }
                        } label: {
                            Label(speaker.speakingID == msg.id ? "停止" : "朗读",
                                  systemImage: speaker.speakingID == msg.id
                                      ? "stop.circle" : "speaker.wave.2")
                                .font(.stv(12))
                        }
                        Button {
                            UIPasteboard.general.string = msg.text
                        } label: {
                            Label("复制", systemImage: "doc.on.doc").font(.stv(12))
                        }
                        if msg.id == store.current?.messages.last(where: { $0.role == .assistant })?.id,
                           !store.sending {
                            Button {
                                store.regenerate()
                            } label: {
                                Label("重答", systemImage: "arrow.clockwise").font(.stv(12))
                            }
                        }
                    }
                    .foregroundStyle(STVTheme.secondary)
                    .padding(.leading, 4)
                }
                Spacer(minLength: 40)
            }
        }
    }

    private func searchCards(_ cards: [AIChatSearchCard], keyword: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(cards) { card in
                HStack(spacing: 8) {
                    Text(card.group).font(.stv(10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(STVTheme.accentSoft, in: Capsule())
                        .foregroundStyle(STVTheme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(card.title).font(.stv(13, weight: .medium))
                            .foregroundStyle(STVTheme.text).lineLimit(1)
                        if !card.meta.isEmpty {
                            Text(card.meta).font(.stv(11))
                                .foregroundStyle(STVTheme.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(STVTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            }
            if let keyword {
                Button {
                    searchSheetKeyword = keyword
                } label: {
                    Label("在全局搜索里打开「\(keyword)」", systemImage: "magnifyingglass")
                        .font(.stv(12, weight: .medium))
                }
                .foregroundStyle(STVTheme.accent)
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    /// 轻量 Markdown（加粗/链接等行内格式），失败回落纯文本。
    private static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    // MARK: 输入区

    private var composer: some View {
        VStack(spacing: 8) {
            if let pendingImage {
                HStack(spacing: 8) {
                    Image(uiImage: pendingImage).resizable().scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Text("将随消息发送，\(store.displayName) 会看这张图")
                        .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    Spacer()
                    Button { self.pendingImage = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(STVTheme.secondary)
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 21)).foregroundStyle(STVTheme.secondary)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel("发图片")
                Button {
                    if dictation.listening {
                        dictation.stop()
                    } else {
                        speaker.stop()
                        dictation.start()
                    }
                } label: {
                    Image(systemName: dictation.listening ? "stop.circle.fill" : "mic.circle")
                        .font(.system(size: 24))
                        .foregroundStyle(dictation.listening ? .red : STVTheme.secondary)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(dictation.listening ? "停止语音输入" : "语音输入")
                TextField(dictation.listening ? "正在听…说完点停止" : "和\(store.displayName)聊聊",
                          text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.stv(15))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(STVTheme.elevated, in: RoundedRectangle(cornerRadius: 18))
                    .focused($inputFocused)
                Button { send() } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(canSend ? STVTheme.accent : STVTheme.tertiary)
                }
                .disabled(!canSend)
                .accessibilityLabel("发送")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var canSend: Bool {
        !store.sending
            && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pendingImage != nil)
    }

    private func send() {
        guard canSend else { return }
        if dictation.listening { dictation.stop() }
        let text = input
        let image = pendingImage
        input = ""
        pendingImage = nil
        store.send(text: text, image: image)
    }
}

// MARK: - 会话列表

private struct AIChatSessionsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AIChatStore.shared
    @State private var renaming: AIChatSession?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.sessions) { session in
                    Button {
                        store.select(session.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: session.id == store.currentID
                                  ? "checkmark.circle.fill" : "bubble.left")
                                .foregroundStyle(session.id == store.currentID
                                                 ? STVTheme.accent : STVTheme.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.title).font(.stv(15, weight: .medium))
                                    .foregroundStyle(STVTheme.text).lineLimit(1)
                                Text(session.messages.last?.text ?? "空对话")
                                    .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(session.updatedAt, style: .date)
                                .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.deleteSession(session.id)
                        } label: { Label("删除", systemImage: "trash") }
                        Button {
                            renaming = session
                            renameText = session.title
                        } label: { Label("改名", systemImage: "pencil") }
                    }
                }
            }
            .navigationTitle("会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.newSession()
                        dismiss()
                    } label: { Image(systemName: "square.and.pencil") }
                }
            }
            .alert("会话改名", isPresented: Binding(
                get: { renaming != nil }, set: { if !$0 { renaming = nil } }
            )) {
                TextField("标题", text: $renameText)
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") {
                    if let renaming { store.renameSession(renaming.id, title: renameText) }
                    renaming = nil
                }
            }
        }
        .presentationDetents([.fraction(0.64), .large])
    }
}

// MARK: - 设置（人格 / 记忆 / 语音 / 接口）

private struct AIChatSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AIChatStore.shared
    @ObservedObject private var speaker = AIChatSpeaker.shared
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var newMemory = ""
    @State private var confirmClearMemory = false
    @State private var confirmClearChat = false

    var body: some View {
        NavigationStack {
            Form {
                Section("人格") {
                    HStack {
                        Text("名字")
                        Spacer()
                        TextField("给它起个名字", text: $store.name)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 180)
                    }
                    Picker("性格", selection: $store.persona) {
                        ForEach(AIChatPersona.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    TextField(store.persona == .custom
                              ? "自定义人格设定，如：你是…说话风格…"
                              : "补充设定（可空），如：多用四川话",
                              text: $store.customPrompt, axis: .vertical)
                        .lineLimit(1...4)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("头像").font(.stv(13)).foregroundStyle(STVTheme.secondary)
                        HStack(spacing: 10) {
                            ForEach(AIChatStore.avatarChoices, id: \.self) { symbol in
                                Button { store.avatarSymbol = symbol } label: {
                                    ZStack {
                                        Circle()
                                            .fill(store.avatarSymbol == symbol
                                                  ? STVTheme.accentSoft : STVTheme.elevated)
                                        Image(systemName: symbol)
                                            .foregroundStyle(store.avatarSymbol == symbol
                                                             ? STVTheme.accent : STVTheme.secondary)
                                    }
                                    .frame(width: 36, height: 36)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("活泼程度")
                            Spacer()
                            Text(String(format: "%.1f", store.temperature))
                                .foregroundStyle(STVTheme.secondary).monospacedDigit()
                        }
                        Slider(value: $store.temperature, in: 0...1.5, step: 0.1)
                    }
                }

                Section {
                    Toggle("启用长期记忆", isOn: $store.memoryEnabled)
                    Toggle("自动提炼记忆（每轮多调一次模型）", isOn: $store.autoMemory)
                        .disabled(!store.memoryEnabled)
                    Button("从当前对话提炼记忆") {
                        store.extractMemories()
                        dismiss()
                    }
                    .disabled(!store.memoryEnabled || store.sending)
                    ForEach(Array(store.memories.enumerated()), id: \.offset) { _, fact in
                        Text(fact).font(.stv(13))
                    }
                    .onDelete { store.deleteMemory(at: $0) }
                    HStack {
                        TextField("手动记一条，如：喜欢悬疑剧", text: $newMemory)
                        Button("记下") {
                            store.addMemory(newMemory)
                            newMemory = ""
                        }
                        .disabled(newMemory.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if !store.memories.isEmpty {
                        Button("清空全部记忆", role: .destructive) { confirmClearMemory = true }
                    }
                } header: {
                    Text("记忆（\(store.memories.count) 条，只存本机）")
                } footer: {
                    Text("聊天里说「记住…」也会记。记忆会随对话发给你自己的模型接口。")
                }

                Section("能力") {
                    Toggle("工具调用（找剧 / 观影记录 / 记事）", isOn: $store.toolsEnabled)
                    Text("找剧走 App 内全局搜索，只推荐真实搜到的；模型不支持工具时自动降级纯聊天。图片理解需要模型支持视觉（如 gpt-4o）。")
                        .font(.stv(11)).foregroundStyle(STVTheme.secondary)
                }

                Section("语音") {
                    Toggle("回复自动朗读", isOn: $store.autoSpeak)
                    Picker("音色", selection: $store.voiceIdentifier) {
                        Text("系统默认中文").tag("")
                        ForEach(AIChatSpeaker.chineseVoices, id: \.identifier) { voice in
                            Text("\(voice.name)（\(voice.language)）").tag(voice.identifier)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("语速")
                        Slider(value: $store.voiceRate, in: 0.35...0.6)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("音调")
                        Slider(value: $store.voicePitch, in: 0.6...1.6)
                    }
                    Button(speaker.isSpeaking ? "停止试听" : "试听一句") {
                        if speaker.isSpeaking {
                            speaker.stop()
                        } else {
                            speaker.speak("你好，我是\(store.displayName)，以后陪你一起追剧。", store: store)
                        }
                    }
                }

                Section {
                    TextField("接口地址（OpenAI 兼容）", text: $baseURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("文本/视觉模型名", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("你的 API key（全套共用）", text: $apiKey)
                } header: {
                    Text("模型接口（自备 key）")
                } footer: {
                    Text("key 只存本机钥匙串；对话与记忆只存本机。")
                }

                Section {
                    Button("导出当前对话（复制）") {
                        let text = (store.current?.messages ?? [])
                            .map { ($0.role == .user ? "我：" : "\(store.displayName)：") + $0.text }
                            .joined(separator: "\n\n")
                        UIPasteboard.general.string = text
                    }
                    Button("清空当前对话", role: .destructive) { confirmClearChat = true }
                }
            }
            .navigationTitle("\(store.displayName) 设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .onAppear {
                let c = AIPluginFactory.Config.load()
                baseURL = c.baseURL; model = c.model; apiKey = c.apiKey
            }
            .onDisappear {
                AIPluginFactory.Config(baseURL: baseURL, model: model, apiKey: apiKey).save()
                speaker.stop()
            }
            .confirmationDialog("清空全部记忆？", isPresented: $confirmClearMemory,
                                titleVisibility: .visible) {
                Button("清空", role: .destructive) { store.clearMemories() }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("清空当前对话？", isPresented: $confirmClearChat,
                                titleVisibility: .visible) {
                Button("清空", role: .destructive) { store.clearCurrent() }
                Button("取消", role: .cancel) {}
            }
        }
        .presentationDetents([.fraction(0.8), .large])
    }
}

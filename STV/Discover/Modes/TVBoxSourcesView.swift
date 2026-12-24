import SwiftUI
import UIKit

/// 影视 TVBox 入口页：有源时是通用网格 + 片源管理条；无源时是引导页
/// （不进空壳网格、不假装有内容）；内核拉不到源列表时错误显形 + 重试。
/// 片源的增删改/启用全走内核 `/api/v1/tvbox/sources`（见
/// CoreModeClient+TVBox.swift 的语义说明），本地不存第二份。
struct TVBoxHomeView: View {
    let platform: DiscoverPlatform
    @ObservedObject private var search: PlatformSearchModel
    private let reloadToken: Int

    @State private var sources: CoreTVBoxSources?
    @State private var loadError: String?
    @State private var loading = false
    @State private var showManage = false
    @State private var manageIntent: TVBoxManageIntent = .list
    /// 源变更后 +1，驱动通用网格重拉（换订阅后内容必须跟着换）。
    @State private var localReload = 0

    init(platform: DiscoverPlatform, search: PlatformSearchModel, reloadToken: Int = 0) {
        self.platform = platform
        self._search = ObservedObject(wrappedValue: search)
        self.reloadToken = reloadToken
    }

    var body: some View {
        Group {
            if let sources, !sources.isEmpty, sources.subs.isEmpty {
                // 只有直播/网盘、没有订阅：发现/片库频道需要订阅，通用网格
                // 只会报错；如实说明并给管理入口，不进空壳。
                noSubscriptionGuide(sources)
            } else if let sources, !sources.isEmpty {
                VStack(spacing: 0) {
                    manageBar(sources)
                    PlatformHomeView(platform: platform, search: search,
                                     showsOwnSearch: false,
                                     reloadToken: reloadToken + localReload)
                        .id(platform.id)
                }
            } else if sources != nil {
                guide
            } else if let loadError {
                errorGuide(loadError)
            } else {
                VStack(spacing: 10) {
                    DSSpinner(tint: STVTheme.accent)
                    Text("正在读取片源…").font(.stv(13)).foregroundStyle(STVTheme.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(STVTheme.bg.ignoresSafeArea())
        .task { await load() }
        .onChange(of: reloadToken) { _ in Task { await load() } }
        .sheet(isPresented: $showManage) {
            TVBoxSourcesSheet(intent: manageIntent) {
                localReload += 1
                Task { await load() }
            }
        }
        .accessibilityIdentifier("screen.tvbox")
    }

    private func load() async {
        guard MyDouyinCoreBuiltin.isLinked else {
            loadError = "内核未内置，TVBox 片源由内核解析，当前构建暂时用不了。"
            sources = nil
            return
        }
        loading = true
        do {
            sources = try await CoreModeClient.shared.tvboxSources()
            loadError = nil
        } catch {
            // 已有源时刷新失败不把页面打回引导页，只在下次进管理页时显形。
            if sources == nil {
                loadError = "读取片源失败：\(Self.message(error))"
            }
        }
        loading = false
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: 有源：管理条

    private func manageBar(_ sources: CoreTVBoxSources) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "play.square.stack.fill")
                .font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.accent)
            Text(manageBarText(sources))
                .font(.stv(13, weight: .medium)).foregroundStyle(STVTheme.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                DS.tick()
                manageIntent = .list
                showManage = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3").font(.stv(12, weight: .semibold))
                    Text("片源管理").font(.stv(13, weight: .semibold))
                }
                .foregroundStyle(STVTheme.accent)
                .padding(.horizontal, 12).frame(height: 34)
                .background(STVTheme.accentSoft, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tvbox.manage")
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.vertical, 6)
    }

    private func manageBarText(_ sources: CoreTVBoxSources) -> String {
        if let active = sources.activeSub {
            let sites = sources.siteList.count
            return sites > 0 ? "\(active.displayName) · \(sites) 个站点" : active.displayName
        }
        if !sources.liveList.isEmpty { return "直播源 \(sources.liveList.count) 个" }
        return "网盘源 \(sources.diskList.count) 个"
    }

    // MARK: 无源引导 / 错误

    private var guide: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "play.square.stack")
                    .font(.stv(44, weight: .light)).foregroundStyle(STVTheme.accent)
                    .padding(.top, 48)
                Text("还没有 TVBox 片源")
                    .font(.stv(19, weight: .bold)).foregroundStyle(STVTheme.text)
                Text("TVBox 不自带内容：添加一个订阅地址（TVBox 配置链接），内核会解析出站点、影视与直播；也可以添加 M3U/TXT 直播列表，或 OpenList / WebDAV 网盘。添加时内核会先真实加载校验，地址不对会直接报错。")
                    .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 10) {
                    guideButton("添加订阅", symbol: "link.badge.plus", filled: true) {
                        manageIntent = .add(.sub)
                    }
                    guideButton("粘贴链接 / 文本导入", symbol: "doc.on.clipboard", filled: false) {
                        manageIntent = .importText
                    }
                    guideButton("添加直播 / 网盘", symbol: "dot.radiowaves.left.and.right", filled: false) {
                        manageIntent = .list
                    }
                }
                .padding(.top, 6)
                Text("订阅同时只启用一个；源数据保存在本机内核里，随备份一起走。")
                    .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 120)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }

    private func guideButton(_ title: String, symbol: String, filled: Bool,
                             action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
            showManage = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.stv(14, weight: .semibold))
                Text(title).font(.stv(15, weight: .semibold))
            }
            .foregroundStyle(filled ? STVTheme.onAccent : STVTheme.accent)
            .frame(maxWidth: .infinity).frame(height: 46)
            .background(filled ? STVTheme.accent : STVTheme.accentSoft, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func noSubscriptionGuide(_ sources: CoreTVBoxSources) -> some View {
        VStack(spacing: 14) {
            manageBar(sources)
            Spacer()
            Image(systemName: "play.square.stack")
                .font(.stv(40, weight: .light)).foregroundStyle(STVTheme.accent)
            Text("还没有订阅源")
                .font(.stv(18, weight: .bold)).foregroundStyle(STVTheme.text)
            Text("已添加\(sources.liveList.isEmpty ? "" : " \(sources.liveList.count) 个直播源")\(sources.diskList.isEmpty ? "" : " \(sources.diskList.count) 个网盘源")，但发现/片库需要一个 TVBox 订阅才能出内容。添加订阅后直播与网盘会一起聚合。")
                .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 28)
            guideButton("添加订阅", symbol: "link.badge.plus", filled: true) {
                manageIntent = .add(.sub)
            }
            .padding(.horizontal, 28)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorGuide(_ message: String) -> some View {
        VStack(spacing: 14) {
            DSEmptyState("片源读取失败", systemImage: "wifi.exclamationmark",
                         message: message)
            HStack(spacing: 10) {
                Button {
                    DS.tick()
                    Task { await load() }
                } label: {
                    Text(loading ? "重试中…" : "重试")
                        .font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.onAccent)
                        .padding(.horizontal, 22).frame(height: 42)
                        .background(STVTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(loading)
                Button {
                    DS.tick()
                    manageIntent = .list
                    showManage = true
                } label: {
                    Text("片源管理")
                        .font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.accent)
                        .padding(.horizontal, 22).frame(height: 42)
                        .background(STVTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }
}

/// 打开管理页时的意图（引导页直达添加/导入，不用再点一次）。
enum TVBoxManageIntent: Equatable {
    case list
    case add(TVBoxSourceKind)
    case importText
}

// MARK: - 片源管理

struct TVBoxSourcesSheet: View {
    var intent: TVBoxManageIntent = .list
    /// 任何源变更后回调（入口页重拉源列表 + 网格内容）。
    var onChanged: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var sources: CoreTVBoxSources?
    @State private var loading = false
    @State private var busyID: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var editor: TVBoxEditorState?
    @State private var showImport = false
    @State private var removing: TVBoxRemoval?
    @State private var didApplyIntent = false

    private var linked: Bool { MyDouyinCoreBuiltin.isLinked }

    var body: some View {
        AppModalContainer(
            title: "TVBox 片源",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                addRow
                if let error { banner(error, icon: "exclamationmark.triangle.fill", warm: true) }
                if let notice { banner(notice, icon: "checkmark.circle.fill", warm: false) }
                content
                Text("订阅同时只启用一个：启用另一个即禁用当前，全部停用请删除。直播与网盘没有启用开关，添加后全部参与聚合。编辑订阅会重新校验地址，校验不过旧源不受影响。")
                    .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.large])
        .task {
            await load()
            applyIntentOnce()
        }
        .sheet(item: $editor) { state in
            TVBoxSourceEditorSheet(state: state, sources: sources) { message in
                notice = message
                error = nil
                onChanged()
                Task { await load() }
            }
        }
        .sheet(isPresented: $showImport) {
            TVBoxImportSheet { message in
                notice = message
                onChanged()
                Task { await load() }
            }
        }
        .dsConfirm("删除「\(removing?.name ?? "")」？",
                   isPresented: Binding(get: { removing != nil },
                                        set: { if !$0 { removing = nil } }),
                   message: removing?.kind == .sub
                       ? "删除后这个订阅的站点与内容会消失；若它正启用，内核会切到下一个订阅（没有则回到无源状态）。"
                       : "删除后这个源不再参与聚合，重新添加可恢复。",
                   confirm: "删除") {
            if let target = removing { remove(target) }
            removing = nil
        }
        .accessibilityIdentifier("screen.tvboxSources")
    }

    private func applyIntentOnce() {
        guard !didApplyIntent else { return }
        didApplyIntent = true
        switch intent {
        case .list: break
        case .add(let kind): editor = TVBoxEditorState(kind: kind)
        case .importText: showImport = true
        }
    }

    private func load() async {
        guard linked else {
            error = "内核未内置，TVBox 片源由内核解析，当前构建暂时管理不了。"
            return
        }
        loading = true
        do {
            sources = try await CoreModeClient.shared.tvboxSources()
            if error?.hasPrefix("读取片源失败") == true { error = nil }
        } catch {
            self.error = "读取片源失败：\(TVBoxHomeView.message(error))"
        }
        loading = false
    }

    // MARK: 添加入口

    private var addRow: some View {
        HStack(spacing: 8) {
            addButton("订阅", symbol: "link.badge.plus") { editor = TVBoxEditorState(kind: .sub) }
            addButton("直播", symbol: "dot.radiowaves.left.and.right") { editor = TVBoxEditorState(kind: .live) }
            addButton("网盘", symbol: "externaldrive.badge.plus") { editor = TVBoxEditorState(kind: .disk) }
            addButton("粘贴导入", symbol: "doc.on.clipboard") { showImport = true }
            Button {
                DS.tick()
                Task { await load() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(STVTheme.accentSoft, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .accessibilityLabel("刷新片源列表")
            .accessibilityIdentifier("tvbox.refreshList")
        }
    }

    private func addButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.stv(12, weight: .semibold))
                Text(title).font(.stv(13, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(STVTheme.accent)
            .padding(.horizontal, 10).frame(height: 40)
            .background(STVTheme.accentSoft, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!linked)
        .accessibilityIdentifier("tvbox.add.\(title)")
    }

    private func banner(_ text: String, icon: String, warm: Bool) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon)
                .font(.stv(13, weight: .semibold))
                .foregroundStyle(warm ? STVTheme.accentWarm : STVTheme.success)
            Text(text).font(.stv(12)).foregroundStyle(STVTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    // MARK: 列表

    @ViewBuilder
    private var content: some View {
        if !linked {
            DSEmptyState("内核未内置", systemImage: "minus.circle",
                         message: "TVBox 片源由内核解析与保存；当前构建没有内置内核。")
        } else if sources == nil {
            HStack(spacing: 8) {
                DSSpinner(tint: STVTheme.accent)
                Text("正在读取片源…").font(.stv(13)).foregroundStyle(STVTheme.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 32)
        } else if let sources {
            if sources.isEmpty {
                DSEmptyState("还没有片源", systemImage: "play.square.stack",
                             message: "点上方「订阅」添加 TVBox 配置链接，或「粘贴导入」一次导入多个。")
            }
            if !sources.subs.isEmpty {
                section("订阅") {
                    ForEach(sources.subs) { sub in subscriptionRow(sub) }
                }
            }
            if !sources.liveList.isEmpty {
                section("直播") {
                    ForEach(sources.liveList) { live in liveRow(live) }
                }
            }
            if !sources.diskList.isEmpty {
                section("网盘") {
                    ForEach(sources.diskList) { disk in diskRow(disk) }
                }
            }
            if !sources.siteList.isEmpty || !(sources.skippedType3 ?? []).isEmpty {
                section("启用订阅的站点") { sitesBlock(sources) }
            }
        }
    }

    private func section<Content: View>(_ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
            content()
        }
    }

    private func card<Content: View>(highlight: Bool = false,
                                     @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .stroke(highlight ? STVTheme.accentLine : STVTheme.borderSubtle,
                        lineWidth: highlight ? 1.2 : 0.7))
    }

    private func iconButton(_ symbol: String, label: String, destructive: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.stv(14, weight: .medium))
                .foregroundStyle(destructive ? STVTheme.accentWarm : STVTheme.secondary)
                .frame(width: 36, height: 36)
                .background(STVTheme.glass, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(busyID != nil)
        .accessibilityLabel(label)
    }

    private func subscriptionRow(_ sub: CoreTVBoxSubscription) -> some View {
        card(highlight: sub.isActive) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: TVBoxSourceKind.sub.symbol)
                        .font(.stv(16, weight: .semibold)).foregroundStyle(STVTheme.accent)
                        .frame(width: 36, height: 36)
                        .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(sub.displayName)
                                .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text)
                                .lineLimit(1)
                            if sub.isActive {
                                Text("已启用")
                                    .font(.stv(10, weight: .semibold)).foregroundStyle(STVTheme.onAccent)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(STVTheme.accent, in: Capsule())
                            }
                        }
                        Text(sub.url ?? "")
                            .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    if busyID == sub.id {
                        DSSpinner(tint: STVTheme.accent).frame(width: 36, height: 36)
                    }
                }
                HStack(spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { sub.isActive },
                        set: { on in
                            if on { activate(sub) }
                            else {
                                error = "内核同时只启用一个订阅：启用另一个即禁用「\(sub.displayName)」；想全部停用请删除它。"
                                notice = nil
                            }
                        })) {
                        Text(sub.isActive ? "启用中" : "启用")
                            .font(.stv(13, weight: .medium)).foregroundStyle(STVTheme.text)
                    }
                    .toggleStyle(DSSwitch())
                    .disabled(busyID != nil)
                    .accessibilityIdentifier("tvbox.sub.toggle.\(sub.id)")
                    Spacer(minLength: 0)
                    iconButton("arrow.clockwise", label: "刷新订阅 \(sub.displayName)") { refresh(sub) }
                    iconButton("pencil", label: "编辑订阅 \(sub.displayName)") {
                        editor = TVBoxEditorState(kind: .sub, editingID: sub.id,
                                                  name: sub.name ?? "", url: sub.url ?? "",
                                                  userAgent: sub.userAgent ?? "",
                                                  wasActive: sub.isActive)
                    }
                    iconButton("trash", label: "删除订阅 \(sub.displayName)", destructive: true) {
                        removing = TVBoxRemoval(kind: .sub, id: sub.id, name: sub.displayName)
                    }
                }
            }
        }
        .accessibilityIdentifier("tvbox.sub.\(sub.id)")
    }

    private func liveRow(_ live: CoreTVBoxLive) -> some View {
        card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: TVBoxSourceKind.live.symbol)
                    .font(.stv(16, weight: .semibold)).foregroundStyle(STVTheme.accent)
                    .frame(width: 36, height: 36)
                    .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(live.displayName)
                            .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text)
                            .lineLimit(1)
                        if live.isFromSub {
                            Text("订阅自带")
                                .font(.stv(10, weight: .medium)).foregroundStyle(STVTheme.tertiary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(STVTheme.glass, in: Capsule())
                        }
                    }
                    Text(live.url ?? "")
                        .font(.stv(11)).foregroundStyle(STVTheme.tertiary).lineLimit(2)
                }
                Spacer(minLength: 4)
                if busyID == live.id {
                    DSSpinner(tint: STVTheme.accent).frame(width: 36, height: 36)
                } else if !live.isFromSub {
                    iconButton("arrow.clockwise", label: "刷新直播源 \(live.displayName)") { refresh(live) }
                    iconButton("pencil", label: "编辑直播源 \(live.displayName)") {
                        editor = TVBoxEditorState(kind: .live, editingID: live.id,
                                                  name: live.name ?? "", url: live.url ?? "",
                                                  userAgent: live.userAgent ?? "")
                    }
                    iconButton("trash", label: "删除直播源 \(live.displayName)", destructive: true) {
                        removing = TVBoxRemoval(kind: .live, id: live.id, name: live.displayName)
                    }
                }
            }
        }
        .accessibilityIdentifier("tvbox.live.\(live.id)")
    }

    private func diskRow(_ disk: CoreTVBoxDisk) -> some View {
        card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: TVBoxSourceKind.disk.symbol)
                    .font(.stv(16, weight: .semibold)).foregroundStyle(STVTheme.accent)
                    .frame(width: 36, height: 36)
                    .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(disk.displayName)
                            .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text)
                            .lineLimit(1)
                        Text(disk.isWebDAV ? "WebDAV" : "OpenList")
                            .font(.stv(10, weight: .medium)).foregroundStyle(STVTheme.tertiary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(STVTheme.glass, in: Capsule())
                    }
                    Text([disk.url ?? "", disk.username ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.stv(11)).foregroundStyle(STVTheme.tertiary).lineLimit(2)
                }
                Spacer(minLength: 4)
                if busyID == disk.id {
                    DSSpinner(tint: STVTheme.accent).frame(width: 36, height: 36)
                } else {
                    iconButton("pencil", label: "编辑网盘 \(disk.displayName)") {
                        editor = TVBoxEditorState(kind: .disk, editingID: disk.id,
                                                  name: disk.name ?? "", url: disk.url ?? "",
                                                  diskType: disk.isWebDAV ? "webdav" : "openlist",
                                                  username: disk.username ?? "")
                    }
                    iconButton("trash", label: "删除网盘 \(disk.displayName)", destructive: true) {
                        removing = TVBoxRemoval(kind: .disk, id: disk.id, name: disk.displayName)
                    }
                }
            }
        }
        .accessibilityIdentifier("tvbox.disk.\(disk.id)")
    }

    private func sitesBlock(_ sources: CoreTVBoxSources) -> some View {
        card {
            VStack(alignment: .leading, spacing: 6) {
                if sources.siteList.isEmpty {
                    Text("启用订阅还没加载出站点，点订阅的刷新重新加载。")
                        .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                } else {
                    Text(sources.siteList.map { $0.name ?? $0.key }.joined(separator: " · "))
                        .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let skipped = sources.skippedType3, !skipped.isEmpty {
                    Text("以下站点需要安卓源引擎、本机已跳过：\(skipped.joined(separator: "、"))")
                        .font(.stv(11)).foregroundStyle(STVTheme.accentWarm)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: 动作

    private func activate(_ sub: CoreTVBoxSubscription) {
        guard busyID == nil, !sub.isActive else { return }
        busyID = sub.id
        error = nil
        Task {
            do {
                try await CoreModeClient.shared.activateTVBoxSource(id: sub.id)
                await load()
                await MainActor.run {
                    busyID = nil
                    notice = "已启用「\(sub.displayName)」。"
                    onChanged()
                }
            } catch {
                await MainActor.run {
                    busyID = nil
                    self.error = "启用「\(sub.displayName)」失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }

    /// 刷新 = 同地址重新 POST，内核重新下载并解析配置；刷新非启用订阅后
    /// 把启用位还给原来的订阅，不偷偷切换。
    private func refresh(_ sub: CoreTVBoxSubscription) {
        guard busyID == nil, let url = sub.url, !url.isEmpty else { return }
        let previousActiveID = sources?.activeSub?.id
        busyID = sub.id
        error = nil
        Task {
            do {
                _ = try await CoreModeClient.shared.addTVBoxSource(
                    kind: .sub, name: sub.name ?? "", url: url,
                    userAgent: sub.userAgent ?? "")
                if let previousActiveID, previousActiveID != sub.id {
                    try await CoreModeClient.shared.activateTVBoxSource(id: previousActiveID)
                }
                await load()
                await MainActor.run {
                    busyID = nil
                    let count = sources?.siteList.count ?? 0
                    notice = sub.isActive && count > 0
                        ? "已刷新「\(sub.displayName)」，解析出 \(count) 个站点。"
                        : "已刷新「\(sub.displayName)」。"
                    onChanged()
                }
            } catch {
                await MainActor.run {
                    busyID = nil
                    self.error = "刷新「\(sub.displayName)」失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }

    private func refresh(_ live: CoreTVBoxLive) {
        guard busyID == nil, let url = live.url, !url.isEmpty else { return }
        busyID = live.id
        error = nil
        Task {
            do {
                _ = try await CoreModeClient.shared.addTVBoxSource(
                    kind: .live, name: live.name ?? "", url: url,
                    userAgent: live.userAgent ?? "")
                await load()
                await MainActor.run {
                    busyID = nil
                    notice = "已刷新直播源「\(live.displayName)」。"
                    onChanged()
                }
            } catch {
                await MainActor.run {
                    busyID = nil
                    self.error = "刷新「\(live.displayName)」失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }

    private func remove(_ target: TVBoxRemoval) {
        guard busyID == nil else { return }
        busyID = target.id
        error = nil
        Task {
            do {
                try await CoreModeClient.shared.removeTVBoxSource(id: target.id, kind: target.kind)
                await load()
                await MainActor.run {
                    busyID = nil
                    notice = "已删除「\(target.name)」。"
                    onChanged()
                }
            } catch {
                await MainActor.run {
                    busyID = nil
                    self.error = "删除「\(target.name)」失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }
}

private struct TVBoxRemoval {
    var kind: TVBoxSourceKind
    var id: String
    var name: String
}

// MARK: - 添加 / 编辑

struct TVBoxEditorState: Identifiable {
    var kind: TVBoxSourceKind
    var editingID: String? = nil
    var name: String = ""
    var url: String = ""
    var userAgent: String = ""
    var wasActive: Bool = false
    var diskType: String = "openlist"
    var username: String = ""
    var id: String { kind.rawValue + "|" + (editingID ?? "new") }
    var isEditing: Bool { editingID != nil }
}

struct TVBoxSourceEditorSheet: View {
    let state: TVBoxEditorState
    let sources: CoreTVBoxSources?
    var onSaved: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var url: String
    @State private var userAgent: String
    @State private var diskType: String
    @State private var username: String
    @State private var password = ""
    @State private var token = ""
    @State private var busy = false
    @State private var error: String?

    init(state: TVBoxEditorState, sources: CoreTVBoxSources?,
         onSaved: @escaping (String) -> Void = { _ in }) {
        self.state = state
        self.sources = sources
        self.onSaved = onSaved
        _name = State(initialValue: state.name)
        _url = State(initialValue: state.url)
        _userAgent = State(initialValue: state.userAgent)
        _diskType = State(initialValue: state.diskType)
        _username = State(initialValue: state.username)
    }

    private var trimmedURL: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var urlLooksValid: Bool {
        guard let u = URL(string: trimmedURL), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https", u.host != nil else { return false }
        return true
    }
    private var title: String {
        (state.isEditing ? "编辑" : "添加") + state.kind.title
            + (state.kind == .disk ? "" : "源")
    }

    var body: some View {
        AppModalContainer(
            title: title,
            cancelTitle: "取消",
            confirmTitle: busy ? "校验中…" : "保存",
            confirmDisabled: busy || !urlLooksValid,
            onCancel: { dismiss() },
            onConfirm: { save() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text(hint)
                    .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                field("名称（可空）", text: $name, placeholder: "如：我的订阅")
                field(urlLabel, text: $url, placeholder: "https://…", mono: true)
                if !trimmedURL.isEmpty, !urlLooksValid {
                    Text("地址需要以 http:// 或 https:// 开头。")
                        .font(.stv(11)).foregroundStyle(STVTheme.accentWarm)
                }
                Button {
                    DS.tick()
                    if let clip = UIPasteboard.general.string?
                        .trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                        url = clip
                    } else {
                        error = "剪贴板里没有文本。"
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.clipboard").font(.stv(12, weight: .semibold))
                        Text("粘贴剪贴板地址").font(.stv(13, weight: .semibold))
                    }
                    .foregroundStyle(STVTheme.accent)
                }
                .buttonStyle(.plain)
                if state.kind == .disk {
                    Picker("类型", selection: $diskType) {
                        Text("OpenList").tag("openlist")
                        Text("WebDAV").tag("webdav")
                    }
                    .pickerStyle(.segmented)
                    field("用户名（可空）", text: $username, placeholder: "")
                    secureField("密码（可空）", text: $password)
                    if diskType == "openlist" {
                        secureField("Token（可空）", text: $token)
                    }
                    if state.isEditing {
                        Text("内核不回显已存的密码/Token，编辑保存时请重新填写，否则会按空密码校验。")
                            .font(.stv(11)).foregroundStyle(STVTheme.accentWarm)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    field("User-Agent（可空）", text: $userAgent,
                          placeholder: "订阅要求特定 UA 时填", mono: true)
                }
                if let error {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accentWarm)
                        Text(error).font(.stv(12)).foregroundStyle(STVTheme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(11)
                    .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                }
                if busy {
                    HStack(spacing: 8) {
                        DSSpinner(tint: STVTheme.accent)
                        Text("内核正在加载校验这个源，订阅可能需要几秒…")
                            .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    }
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("screen.tvboxEditor")
    }

    private var hint: String {
        switch state.kind {
        case .sub:
            return state.isEditing
                ? "保存时内核会重新下载并解析订阅；校验不过不会改动旧源。改地址等于换一个订阅，旧的会在新订阅校验通过后删除。"
                : "粘贴 TVBox 订阅（配置）链接。保存时内核会真实下载并解析，成功后自动启用；解析失败会把原因显示在这里。"
        case .live:
            return "粘贴 M3U / TXT 直播列表链接。保存时内核会加载频道列表校验，成功后参与直播聚合。"
        case .disk:
            return "OpenList / WebDAV 服务器地址。保存时内核会列一次根目录校验连通与账号。"
        }
    }

    private var urlLabel: String {
        switch state.kind {
        case .sub: return "订阅地址"
        case .live: return "直播列表地址"
        case .disk: return "服务器地址"
        }
    }

    private func field(_ label: String, text: Binding<String>,
                       placeholder: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.stv(12, weight: .medium)).foregroundStyle(STVTheme.secondary)
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(mono ? .URL : .default)
                .font(mono ? .system(size: 13, design: .monospaced) : .stv(14))
                .foregroundStyle(STVTheme.text)
                .padding(.horizontal, 12).frame(minHeight: 42)
                .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .stroke(STVTheme.glassBorder, lineWidth: 0.7))
        }
    }

    private func secureField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.stv(12, weight: .medium)).foregroundStyle(STVTheme.secondary)
            SecureField("", text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.stv(14)).foregroundStyle(STVTheme.text)
                .padding(.horizontal, 12).frame(minHeight: 42)
                .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .stroke(STVTheme.glassBorder, lineWidth: 0.7))
        }
    }

    /// 编辑语义（内核无 edit 端点）：先 POST 新值让内核校验落盘，成功后
    /// 才删旧 id（URL 没变时同 id、跳过删除）；编辑非启用订阅时 POST 会
    /// 把它变成启用，保存后把启用位还给原来的订阅。
    private func save() {
        guard !busy, urlLooksValid else { return }
        busy = true
        error = nil
        let previousActiveID = sources?.activeSub?.id
        Task {
            do {
                let newID = try await CoreModeClient.shared.addTVBoxSource(
                    kind: state.kind,
                    name: name.trimmingCharacters(in: .whitespaces),
                    url: trimmedURL,
                    userAgent: userAgent.trimmingCharacters(in: .whitespaces),
                    diskType: diskType,
                    username: username.trimmingCharacters(in: .whitespaces),
                    password: password,
                    token: token.trimmingCharacters(in: .whitespaces))
                if let editingID = state.editingID, !newID.isEmpty, newID != editingID {
                    try await CoreModeClient.shared.removeTVBoxSource(id: editingID, kind: state.kind)
                }
                if state.kind == .sub, state.isEditing, !state.wasActive,
                   let previousActiveID, previousActiveID != newID {
                    try await CoreModeClient.shared.activateTVBoxSource(id: previousActiveID)
                }
                await MainActor.run {
                    busy = false
                    let display = name.trimmingCharacters(in: .whitespaces)
                    onSaved(state.isEditing
                        ? "已保存\(state.kind.title)源\(display.isEmpty ? "" : "「\(display)」")。"
                        : "已添加\(state.kind.title)源\(display.isEmpty ? "" : "「\(display)」")"
                            + (state.kind == .sub ? "，并已启用。" : "。"))
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    busy = false
                    self.error = "保存失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }
}

// MARK: - 粘贴导入

struct TVBoxImportSheet: View {
    var onImported: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var defaultKind: TVBoxSourceKind = .sub
    @State private var importing = false
    @State private var results: [ImportResult] = []

    private struct ImportResult: Identifiable {
        var item: TVBoxImportItem
        var error: String?
        var id: String { item.id }
    }

    private var items: [TVBoxImportItem] {
        TVBoxImportParser.parse(text, defaultKind: defaultKind)
    }

    var body: some View {
        AppModalContainer(
            title: "粘贴导入",
            cancelTitle: "取消",
            confirmTitle: importing ? "导入中…" : "导入 \(items.count) 个",
            confirmDisabled: importing || items.isEmpty,
            onCancel: { dismiss() },
            onConfirm: { runImport() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text("粘贴一个或多个链接（一行一个，可带名称，如「名称,链接」），或整段分享文本 / JSON。M3U/M3U8 会自动识别为直播源，其余按下面选的类型导入；每个源都会经内核真实校验，失败的会逐条显示原因；导入多个订阅时最后一个成为启用订阅。")
                    .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("默认类型", selection: $defaultKind) {
                    Text("订阅").tag(TVBoxSourceKind.sub)
                    Text("直播").tag(TVBoxSourceKind.live)
                }
                .pickerStyle(.segmented)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $text)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(STVTheme.text)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 130)
                        .padding(8)
                        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                            .stroke(STVTheme.glassBorder, lineWidth: 0.7))
                    if text.isEmpty {
                        Text("https://…")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(STVTheme.tertiary)
                            .padding(.horizontal, 13).padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }
                HStack(spacing: 14) {
                    Button {
                        DS.tick()
                        if let clip = UIPasteboard.general.string, !clip.isEmpty {
                            text = clip
                            results = []
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.clipboard").font(.stv(12, weight: .semibold))
                            Text("粘贴剪贴板").font(.stv(13, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.accent)
                    }
                    .buttonStyle(.plain)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(items.isEmpty
                             ? "没识别到 http(s) 链接，检查粘贴内容。"
                             : "识别到 \(items.count) 个源")
                            .font(.stv(12))
                            .foregroundStyle(items.isEmpty ? STVTheme.accentWarm : STVTheme.secondary)
                    }
                }
                if !items.isEmpty, results.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(items) { item in
                            HStack(spacing: 7) {
                                Image(systemName: item.kind.symbol)
                                    .font(.stv(12, weight: .semibold)).foregroundStyle(STVTheme.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.name.isEmpty ? item.url : item.name)
                                        .font(.stv(13, weight: .medium)).foregroundStyle(STVTheme.text)
                                        .lineLimit(1)
                                    if !item.name.isEmpty {
                                        Text(item.url).font(.stv(11))
                                            .foregroundStyle(STVTheme.tertiary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                Text(item.kind.title)
                                    .font(.stv(10, weight: .medium)).foregroundStyle(STVTheme.tertiary)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(STVTheme.glass, in: Capsule())
                            }
                        }
                    }
                    .padding(11)
                    .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                }
                if !results.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(results) { result in
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: result.error == nil
                                      ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.stv(13, weight: .semibold))
                                    .foregroundStyle(result.error == nil
                                                     ? STVTheme.success : STVTheme.accentWarm)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(result.item.name.isEmpty
                                         ? result.item.url : result.item.name)
                                        .font(.stv(13, weight: .medium)).foregroundStyle(STVTheme.text)
                                        .lineLimit(1)
                                    if let error = result.error {
                                        Text(error).font(.stv(11)).foregroundStyle(STVTheme.accentWarm)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                    }
                    .padding(11)
                    .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("screen.tvboxImport")
    }

    private func runImport() {
        let pending = items
        guard !pending.isEmpty, !importing else { return }
        importing = true
        results = []
        Task {
            var done: [ImportResult] = []
            for item in pending {
                do {
                    _ = try await CoreModeClient.shared.addTVBoxSource(
                        kind: item.kind, name: item.name, url: item.url)
                    done.append(ImportResult(item: item, error: nil))
                } catch {
                    done.append(ImportResult(item: item,
                                             error: TVBoxHomeView.message(error)))
                }
                let snapshot = done
                await MainActor.run { results = snapshot }
            }
            let ok = done.filter { $0.error == nil }.count
            await MainActor.run {
                importing = false
                if ok > 0 {
                    onImported(ok == done.count
                               ? "已导入 \(ok) 个源。"
                               : "已导入 \(ok)/\(done.count) 个源，失败原因见导入页。")
                }
                if ok == done.count { dismiss() }
            }
        }
    }
}

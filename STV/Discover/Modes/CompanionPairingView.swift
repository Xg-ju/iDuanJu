import SwiftUI
import UIKit

/// 「我的」页客厅伴侣入口（设置区独立一节，不动账号卡）。
struct CompanionSettingsSection: View {
    @State private var showPairing = false
    @State private var subtitle = "与电脑端 MyDouyin 配对，借用安卓源引擎"

    var body: some View {
        DSSection("客厅伴侣", separatorInset: 58) {
            DSRow("客厅伴侣配对",
                  icon: "desktopcomputer.and.macbook",
                  subtitle: subtitle,
                  chevron: true) {
                showPairing = true
            }
            .accessibilityIdentifier("profile.companion")
        }
        .task { await refreshSubtitle() }
        .sheet(isPresented: $showPairing, onDismiss: {
            Task { await refreshSubtitle() }
        }) {
            CompanionPairingSheet()
        }
    }

    private func refreshSubtitle() async {
        guard MyDouyinCoreBuiltin.isLinked,
              let status = try? await CoreModeClient.shared.companionStatus() else {
            subtitle = MyDouyinCoreBuiltin.isLinked
                ? "与电脑端 MyDouyin 配对，借用安卓源引擎"
                : "内核未内置，暂不可用"
            return
        }
        if status.isPaired {
            subtitle = "已配对 \(status.displayName) · \(status.isOnline ? "在线" : "离线")"
        } else {
            subtitle = "未配对 · 与电脑端 MyDouyin 配对，借用安卓源引擎"
        }
    }
}

/// 客厅伴侣配对页：状态 / 局域网发现 / 手填地址+配对码 / 已保存切换。
/// 全走内核 `/api/v1/companion/*`（见 CoreModeClient+Companion.swift）；
/// 配对码只在本次请求里用，不保存。
struct CompanionPairingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var status: CoreCompanionStatus?
    @State private var loading = false
    @State private var discovering = false
    @State private var peers: [CoreCompanionPeer] = []
    @State private var discoveredOnce = false
    @State private var host = ""
    @State private var code = ""
    @State private var busy: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var confirmUnpair = false
    @State private var removingSaved: CoreCompanionSaved?

    private var linked: Bool { MyDouyinCoreBuiltin.isLinked }
    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canPair: Bool {
        linked && busy == nil && !trimmedHost.isEmpty && trimmedCode.count == 6
    }

    var body: some View {
        AppModalContainer(
            title: "客厅伴侣",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Text("在电脑上打开 MyDouyin 的客厅伴侣服务，与手机连同一局域网后配对。配对后 TVBox 里需要安卓源引擎的站点可以借电脑运行，电脑的配置、登录与观看记录也会同步过来。")
                    .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error { banner(error, icon: "exclamationmark.triangle.fill", warm: true) }
                if let notice { banner(notice, icon: "checkmark.circle.fill", warm: false) }
                if !linked {
                    DSEmptyState("内核未内置", systemImage: "minus.circle",
                                 message: "客厅伴侣由内核连接；当前构建没有内置内核，暂时配不了对。")
                } else if status == nil {
                    HStack(spacing: 8) {
                        DSSpinner(tint: STVTheme.accent)
                        Text("正在读取配对状态…").font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                } else if let status {
                    statusCard(status)
                    if !status.savedList.isEmpty { savedSection(status) }
                    discoverSection
                    pairSection
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.large])
        .task { await load() }
        .dsConfirm("解除与「\(status?.displayName ?? "客厅伴侣")」的配对？",
                   isPresented: $confirmUnpair,
                   message: "解除后需要安卓源引擎的 TVBox 站点将不可用；已同步到本机的配置与记录保留。重新配对需要电脑上新的配对码。",
                   confirm: "解除配对") { unpair() }
        .dsConfirm("删除已保存的「\(removingSaved?.displayName ?? "")」？",
                   isPresented: Binding(get: { removingSaved != nil },
                                        set: { if !$0 { removingSaved = nil } }),
                   message: "删除后这台电脑的配对记录与同步快照会移除，再次使用需重新配对。",
                   confirm: "删除") {
            if let saved = removingSaved { removeSaved(saved) }
            removingSaved = nil
        }
        .accessibilityIdentifier("screen.companion")
    }

    private func load() async {
        guard linked else { return }
        loading = true
        do {
            status = try await CoreModeClient.shared.companionStatus()
            if error?.hasPrefix("读取配对状态失败") == true { error = nil }
        } catch {
            self.error = "读取配对状态失败：\(TVBoxHomeView.message(error))"
            if status == nil {
                status = CoreCompanionStatus() // 让配对表单仍可用，错误已显形
            }
        }
        loading = false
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

    // MARK: 状态

    private func statusCard(_ status: CoreCompanionStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .font(.stv(18, weight: .semibold)).foregroundStyle(STVTheme.accent)
                    .frame(width: 42, height: 42)
                    .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.isPaired ? status.displayName : "尚未配对")
                        .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(status.isPaired
                                  ? (status.isOnline ? STVTheme.success : STVTheme.accentWarm)
                                  : STVTheme.tertiary)
                            .frame(width: 6, height: 6)
                        Text(statusText(status))
                            .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                Button {
                    DS.tick()
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
                        .frame(width: 34, height: 34)
                        .background(STVTheme.accentSoft, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(loading)
                .accessibilityLabel("刷新配对状态")
            }
            if status.isPaired {
                HStack(spacing: 8) {
                    actionButton(busy == "sync" ? "同步中…" : "立即同步",
                                 symbol: "arrow.triangle.2.circlepath", filled: true) { sync() }
                    actionButton("解除配对", symbol: "link.badge.minus", filled: false) {
                        confirmUnpair = true
                    }
                }
            }
        }
        .padding(12)
        .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
    }

    private func statusText(_ status: CoreCompanionStatus) -> String {
        guard status.isPaired else { return "在下方发现或手填电脑地址配对" }
        var parts = [status.isOnline ? "在线" : "离线（电脑未开机或不在同一局域网）"]
        if let host = status.host, !host.isEmpty {
            parts.append(status.port.map { "\(host):\($0)" } ?? host)
        }
        if let last = status.lastSyncAt, !last.isEmpty {
            parts.append("上次同步 \(Self.shortTime(last))")
        }
        return parts.joined(separator: " · ")
    }

    private static func shortTime(_ rfc3339: String) -> String {
        let parser = ISO8601DateFormatter()
        guard let date = parser.date(from: rfc3339) else { return rfc3339 }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func actionButton(_ title: String, symbol: String, filled: Bool,
                              action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.stv(12, weight: .semibold))
                Text(title).font(.stv(13, weight: .semibold))
            }
            .foregroundStyle(filled ? STVTheme.onAccent : STVTheme.accentWarm)
            .padding(.horizontal, 14).frame(height: 38)
            .background(filled ? STVTheme.accent : STVTheme.accentWarm.opacity(0.12),
                        in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy != nil)
    }

    // MARK: 已保存

    private func savedSection(_ status: CoreCompanionStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已保存的伴侣").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
            ForEach(status.savedList) { saved in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(saved.displayName)
                                .font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.text)
                                .lineLimit(1)
                            if saved.active == true {
                                Text(saved.online == true ? "使用中 · 在线" : "使用中")
                                    .font(.stv(10, weight: .semibold)).foregroundStyle(STVTheme.onAccent)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(STVTheme.accent, in: Capsule())
                            }
                        }
                        Text(saved.address)
                            .font(.stv(11)).foregroundStyle(STVTheme.tertiary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if saved.active != true {
                        Button {
                            DS.tick()
                            activate(saved)
                        } label: {
                            Text("切换")
                                .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
                                .padding(.horizontal, 14).frame(height: 32)
                                .background(STVTheme.accentSoft, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy != nil)
                        .accessibilityIdentifier("companion.activate.\(saved.peerId)")
                    }
                    Button {
                        DS.tick()
                        removingSaved = saved
                    } label: {
                        Image(systemName: "trash")
                            .font(.stv(13, weight: .medium)).foregroundStyle(STVTheme.accentWarm)
                            .frame(width: 32, height: 32)
                            .background(STVTheme.accentWarm.opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy != nil)
                    .accessibilityLabel("删除已保存的伴侣 \(saved.displayName)")
                    .accessibilityIdentifier("companion.removeSaved.\(saved.peerId)")
                }
                .padding(12)
                .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
            }
        }
    }

    // MARK: 发现

    private var discoverSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("局域网发现").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
                Spacer()
                Button {
                    DS.tick()
                    discover()
                } label: {
                    HStack(spacing: 5) {
                        if discovering {
                            DSSpinner(size: 14, tint: STVTheme.accent)
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.stv(12, weight: .semibold))
                        }
                        Text(discovering ? "发现中…" : "发现电脑").font(.stv(13, weight: .semibold))
                    }
                    .foregroundStyle(STVTheme.accent)
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(STVTheme.accentSoft, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(discovering || busy != nil)
                .accessibilityIdentifier("companion.discover")
            }
            if discoveredOnce, peers.isEmpty, !discovering {
                Text("没发现电脑：确认电脑端客厅伴侣已开启、两端同一局域网（关 VPN/代理、路由器别开 AP 隔离）；也可以在下方手填地址。")
                    .font(.stv(12)).foregroundStyle(STVTheme.accentWarm)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(peers) { peer in
                Button {
                    DS.tick()
                    host = peer.address
                    notice = "已填入「\(peer.displayName)」的地址，再输入电脑上显示的 6 位配对码。"
                    error = nil
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer")
                            .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.accent)
                            .frame(width: 36, height: 36)
                            .background(STVTheme.accentSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.displayName)
                                .font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.text)
                                .lineLimit(1)
                            Text(peer.address)
                                .font(.stv(11)).foregroundStyle(STVTheme.tertiary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text("填入").font(.stv(12, weight: .semibold)).foregroundStyle(STVTheme.accent)
                    }
                    .padding(11)
                    .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                        .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("companion.peer.\(peer.id)")
            }
        }
    }

    // MARK: 手填配对

    private var pairSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(status?.isPaired == true ? "配对另一台电脑" : "手填地址配对")
                .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
            field("电脑地址（IP 或 IP:端口）", text: $host,
                  placeholder: "如 192.168.1.10:32100", keyboard: .URL)
            field("6 位配对码（电脑上显示）", text: $code,
                  placeholder: "如 123456", keyboard: .numberPad)
            if !trimmedCode.isEmpty, trimmedCode.count != 6 {
                Text("配对码是 6 位数字，在电脑的客厅伴侣页面查看。")
                    .font(.stv(11)).foregroundStyle(STVTheme.accentWarm)
            }
            Button {
                DS.tick()
                pair()
            } label: {
                HStack(spacing: 7) {
                    if busy == "pair" { DSSpinner(size: 16, tint: STVTheme.onAccent) }
                    Text(busy == "pair" ? "配对中…" : "配对")
                        .font(.stv(15, weight: .semibold))
                }
                .foregroundStyle(STVTheme.onAccent)
                .frame(maxWidth: .infinity).frame(height: 46)
                .background(canPair ? STVTheme.accent : STVTheme.accent.opacity(0.4),
                            in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canPair)
            .accessibilityIdentifier("companion.pair")
            Text("地址只填 IP 时内核会自己探测端口。配对码一次性使用，不会保存在本机。")
                .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
        }
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String,
                       keyboard: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.stv(12, weight: .medium)).foregroundStyle(STVTheme.secondary)
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(keyboard)
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(STVTheme.text)
                .padding(.horizontal, 12).frame(minHeight: 42)
                .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .stroke(STVTheme.glassBorder, lineWidth: 0.7))
        }
    }

    // MARK: 动作

    private func discover() {
        guard !discovering else { return }
        discovering = true
        error = nil
        Task {
            do {
                peers = try await CoreModeClient.shared.companionDiscover()
            } catch {
                self.error = "发现失败：\(TVBoxHomeView.message(error))"
                peers = []
            }
            discoveredOnce = true
            discovering = false
        }
    }

    private func pair() {
        guard canPair else { return }
        busy = "pair"
        error = nil
        notice = nil
        let hostValue = trimmedHost
        let codeValue = trimmedCode
        Task {
            do {
                let name = try await CoreModeClient.shared.companionPair(
                    host: hostValue, code: codeValue)
                await load()
                await MainActor.run {
                    busy = nil
                    code = ""
                    notice = name.isEmpty
                        ? "配对成功，正在从电脑同步配置与记录。"
                        : "已与「\(name)」配对，正在从电脑同步配置与记录。"
                }
            } catch {
                await MainActor.run {
                    busy = nil
                    self.error = "配对失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }

    private func sync() {
        guard busy == nil else { return }
        busy = "sync"
        error = nil
        notice = nil
        Task {
            do {
                let result = try await CoreModeClient.shared.companionSync()
                await load()
                await MainActor.run {
                    busy = nil
                    notice = "已从电脑同步 \(result.files ?? 0) 项配置与登录、\(result.history ?? 0) 条观看记录。"
                }
            } catch {
                await MainActor.run {
                    busy = nil
                    self.error = "同步失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }

    private func unpair() {
        guard busy == nil else { return }
        busy = "unpair"
        error = nil
        notice = nil
        Task {
            do {
                try await CoreModeClient.shared.companionUnpair()
                await load()
                await MainActor.run {
                    busy = nil
                    notice = "已解除配对。"
                }
            } catch {
                await MainActor.run {
                    busy = nil
                    self.error = "解除配对失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }

    private func activate(_ saved: CoreCompanionSaved) {
        guard busy == nil else { return }
        busy = saved.peerId
        error = nil
        notice = nil
        Task {
            do {
                try await CoreModeClient.shared.companionActivate(peerId: saved.peerId)
                await load()
                await MainActor.run {
                    busy = nil
                    notice = "已切换到「\(saved.displayName)」。"
                }
            } catch {
                await MainActor.run {
                    busy = nil
                    self.error = "切换失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }

    private func removeSaved(_ saved: CoreCompanionSaved) {
        guard busy == nil else { return }
        busy = saved.peerId
        error = nil
        notice = nil
        Task {
            do {
                try await CoreModeClient.shared.companionRemoveSaved(peerId: saved.peerId)
                await load()
                await MainActor.run {
                    busy = nil
                    notice = "已删除「\(saved.displayName)」的配对记录。"
                }
            } catch {
                await MainActor.run {
                    busy = nil
                    self.error = "删除失败：\(TVBoxHomeView.message(error))"
                }
            }
        }
    }
}

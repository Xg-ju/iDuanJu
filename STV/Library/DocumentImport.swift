import SwiftUI

/// 文档类型导入 handler（收敛批6 补批2遗留闭环）：
/// Info.plist 已声明 `.idjbackup` / `.idjplugin`，这里在根层接
/// `onOpenURL`——从文件 App / 分享打开时先确认再动手，取消不做事，
/// 失败给人话 toast。原地打开（LSSupportsOpeningDocumentsInPlace）
/// 拿到的是用户原文件，只读不删。
struct DocumentImportHost: ViewModifier {
    @State private var pendingBackup: PendingBackup?
    @State private var pendingPlugin: PendingInstall?
    @State private var busy = false
    @State private var toast: String?

    private struct PendingBackup: Identifiable {
        let id = UUID()
        let name: String
        let data: Data
    }

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                handle(url)
            }
            .dsConfirm("恢复备份？",
                       isPresented: Binding(get: { pendingBackup != nil },
                                            set: { if !$0 { pendingBackup = nil } }),
                       message: pendingBackup.map {
                           "「\($0.name)」\n恢复会把备份里的插件、收藏、历史、书源与设置合并进本机（按时间取新，不删除本机已有内容）。取消则不做任何事。"
                       },
                       confirm: "恢复备份", destructive: false) {
                guard let pending = pendingBackup, !busy else { return }
                pendingBackup = nil
                busy = true
                Task {
                    do {
                        let summary = try await AppBackup.restore(from: pending.data)
                        AchievementCenter.shared.note("backup.used")
                        toast = summary.toastText
                    } catch {
                        toast = "备份恢复失败：\(userMessage(error))"
                    }
                    busy = false
                }
            }
            .sheet(item: $pendingPlugin) { pending in
                PluginConsentSheet(pending: pending) { ok in
                    pendingPlugin = nil
                    guard ok else { return }
                    do {
                        try PluginStore.shared.commit(pending)
                        AchievementCenter.shared.note("plugin.imported")
                        toast = pending.isUpdate
                            ? "已更新插件「\(pending.manifest.name)」"
                            : "已安装插件「\(pending.manifest.name)」"
                    } catch {
                        toast = "插件安装失败：\(userMessage(error))"
                    }
                }
            }
            .dsToast($toast)
    }

    private func handle(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        guard url.isFileURL, ext == "idjbackup" || ext == "idjplugin" else { return }
        guard !busy, pendingBackup == nil, pendingPlugin == nil else {
            toast = "正在处理上一个文件，请先完成或取消"
            return
        }
        busy = true
        let name = url.lastPathComponent
        let limit = ext == "idjbackup" ? 128 << 20 : 64 << 20
        Task {
            defer { busy = false }
            let data: Data
            do {
                data = try await Self.read(url, limit: limit)
            } catch {
                toast = "打开文件失败：\(userMessage(error))"
                return
            }
            if ext == "idjbackup" {
                guard AppBackup.isBackupData(data) else {
                    toast = "不是有效的备份文件"
                    return
                }
                pendingBackup = PendingBackup(name: name, data: data)
            } else {
                // 插件先校验（不落盘），确认页里看权限再决定装不装。
                switch PluginInstaller.prepareLocalFiles([
                    PluginInstaller.LocalFilePayload(name: name, result: .success(data))
                ]) {
                case .single(let pending):
                    pendingPlugin = pending
                case .backup:
                    toast = "这是备份文件，请改扩展名为 .idjbackup 再打开"
                case .batch:
                    toast = "插件文件无法安装：文件无效"
                case .failed(let failures):
                    toast = "插件文件无法安装：\(failures.first ?? "文件无效")"
                }
            }
        }
    }

    /// 只读读取（security-scoped），绝不删除源文件；超限直接报错。
    private static func read(_ url: URL, limit: Int) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > limit {
                throw CocoaError(.fileReadTooLarge)
            }
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
            return data
        }.value
    }
}

extension View {
    /// 根层文档导入（.idjbackup / .idjplugin 确认流）。
    func documentImportHost() -> some View {
        modifier(DocumentImportHost())
    }
}

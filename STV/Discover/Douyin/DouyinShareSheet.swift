import SwiftUI
import UIKit

// MARK: - 转发（对标 MyDouyin DouyinShareSheetController）
//
// MyDouyin 的「转发」不是系统分享：点开是「分享给朋友」面板——好友/群聊
// 横排头像点按即发卡片（内核 `GET /api/v1/douyin/share/friends` +
// `POST /api/v1/douyin/share`，Go 侧驱动站内分享面板），底部工具行是
// 复制链接 / 系统分享。本文件按同一接口与布局实现；内核没接这两个端点时
// 明确提示并保留复制/系统分享，不假装转发成功。

struct DouyinShareFriend: Decodable, Identifiable, Hashable {
    var id: String
    var uid: String?
    var name: String?
    var nickname: String?
    var avatar: String?
    var group: Bool?

    var displayName: String {
        let nick = (nickname ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !nick.isEmpty { return nick }
        let plain = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? "抖音好友" : plain
    }
    var isGroup: Bool { group == true }
}

private struct DouyinShareFriendsResponse: Decodable {
    var friends: [DouyinShareFriend]?
}

private struct DouyinShareResult: Decodable {
    var ok: Bool?
    var unconfirmed: Bool?
    var noteError: String?
    var message: String?
}

extension CoreModeClient {
    /// 抖音站内分享的好友/群聊列表（需登录）。
    func douyinShareFriends() async throws -> [DouyinShareFriend] {
        let response: DouyinShareFriendsResponse = try await get("/api/v1/douyin/share/friends")
        return response.friends ?? []
    }

    /// 把作品/直播间卡片转发给好友或群聊。`source` 供账号代次守卫识别模式，
    /// 内核忽略未知字段；发送走站内面板可能较慢，失败原样抛出给 UI 讲清。
    func shareDouyin(videoId: String, friend: DouyinShareFriend, note: String) async throws -> (ok: Bool, unconfirmed: Bool, message: String) {
        var body: [String: Any] = [
            "source": "douyin",
            "videoId": videoId,
            "targetId": friend.id,
            "name": friend.displayName,
            "group": friend.isGroup,
            "note": note
        ]
        if let avatar = friend.avatar, !avatar.isEmpty { body["avatar"] = avatar }
        let result: DouyinShareResult = try await post("/api/v1/douyin/share", body: body)
        return (result.ok ?? false, result.unconfirmed ?? false,
                result.message ?? result.noteError ?? "")
    }
}

/// 转发面板：好友横排点按即发 + 附言 + 复制链接/系统分享/打开抖音。
struct DouyinShareSheet: View {
    let card: CoreMediaCard
    let shareURL: URL?
    let shareText: String
    var onLogin: () -> Void = {}
    var onToast: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var friends: [DouyinShareFriend] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var needLogin = false
    @State private var keyword = ""
    @State private var note = ""
    @State private var sendingId: String?
    @State private var sentIds: Set<String> = []

    private var visibleFriends: [DouyinShareFriend] {
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return friends }
        return friends.filter {
            $0.displayName.localizedCaseInsensitiveContains(term)
                || ($0.name ?? "").localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        AppModalContainer("分享给朋友", content: {
            VStack(alignment: .leading, spacing: DS.Space.s14) {
                searchField
                friendsSection
                noteField
                utilityRow
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.bottom, 16)
        })
        .dsSheetChrome([.fraction(0.64), .large])
        .task { await loadFriends() }
        .accessibilityIdentifier("douyin.shareSheet")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.stv(13, weight: .semibold))
                .foregroundStyle(STVTheme.secondary)
            TextField("搜索好友或群聊", text: $keyword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.stv(14))
                .foregroundStyle(STVTheme.text)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(STVTheme.glass, in: Capsule())
        .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
    }

    @ViewBuilder
    private var friendsSection: some View {
        if loading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在加载好友列表…")
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 18)
        } else if let failure {
            VStack(alignment: .leading, spacing: 8) {
                Text(failure)
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.secondary)
                HStack(spacing: DS.Space.s10) {
                    if needLogin {
                        Button {
                            DS.tick()
                            dismiss()
                            onLogin()
                        } label: {
                            Text("去登录抖音")
                                .font(.stv(13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, DS.Space.page)
                                .frame(height: 34)
                                .background(Color(red: 1.0, green: 0.23, blue: 0.36), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        DS.tick()
                        Task { await loadFriends() }
                    } label: {
                        Text("重试")
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(STVTheme.text)
                            .padding(.horizontal, DS.Space.page)
                            .frame(height: 34)
                            .background(STVTheme.glass, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        } else if visibleFriends.isEmpty {
            Text(friends.isEmpty ? "抖音分享列表里还没有好友" : "没有找到匹配的好友")
                .font(.stv(13))
                .foregroundStyle(STVTheme.secondary)
                .padding(.vertical, 18)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(visibleFriends) { friend in
                        friendCell(friend)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func friendCell(_ friend: DouyinShareFriend) -> some View {
        Button {
            DS.tick()
            send(to: friend)
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    DouyinRemoteImage(rawURL: friend.avatar, contentMode: .fill,
                                      maxPixelSize: CoverPixels.thumb) {
                        ZStack {
                            Circle().fill(Color(white: 0.28))
                            Text(String(friend.displayName.prefix(1)))
                                .font(.stv(17, weight: .bold))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .frame(width: 52, height: 52)
                    .clipShape(Circle())
                    if friend.isGroup {
                        Image(systemName: "person.2.fill")
                            .font(.stv(8, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 17, height: 17)
                            .background(Color(red: 1.0, green: 0.23, blue: 0.36), in: Circle())
                            .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1))
                    }
                    if sendingId == friend.id {
                        ProgressView().tint(.white)
                            .frame(width: 52, height: 52)
                            .background(.black.opacity(0.4), in: Circle())
                    } else if sentIds.contains(friend.id) {
                        Image(systemName: "checkmark")
                            .font(.stv(13, weight: .black))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(.black.opacity(0.4), in: Circle())
                    }
                }
                Text(sentIds.contains(friend.id) ? "已分享" : friend.displayName)
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                    .frame(width: 64)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sendingId != nil)
        .accessibilityLabel("转发给\(friend.displayName)")
    }

    private var noteField: some View {
        TextField("附言（可选）：点击上方好友头像即可直接分享", text: $note)
            .font(.stv(13))
            .foregroundStyle(STVTheme.text)
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(STVTheme.glassBorder, lineWidth: 0.7))
    }

    private var utilityRow: some View {
        HStack(spacing: 22) {
            utilityButton(symbol: "link", title: "复制链接") {
                UIPasteboard.general.string = shareURL?.absoluteString ?? shareText
                onToast("链接已复制")
                dismiss()
            }
            if let shareURL {
                ShareLink(item: shareURL) {
                    utilityLabel(symbol: "square.and.arrow.up", title: "系统分享")
                }
                .buttonStyle(.plain)
            } else {
                ShareLink(item: shareText) {
                    utilityLabel(symbol: "square.and.arrow.up", title: "系统分享")
                }
                .buttonStyle(.plain)
            }
            if let shareURL {
                utilityButton(symbol: "arrow.up.forward.app", title: "打开抖音") {
                    UIApplication.shared.open(shareURL)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func utilityButton(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            utilityLabel(symbol: symbol, title: title)
        }
        .buttonStyle(.plain)
    }

    private func utilityLabel(symbol: String, title: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.stv(17, weight: .semibold))
                .foregroundStyle(STVTheme.text)
                .frame(width: 50, height: 50)
                .background(STVTheme.glass, in: Circle())
                .overlay(Circle().stroke(STVTheme.glassBorder, lineWidth: 0.7))
            Text(title)
                .font(.stv(12, weight: .medium))
                .foregroundStyle(STVTheme.text)
                .lineLimit(1)
        }
        .frame(width: 64)
        .contentShape(Rectangle())
    }

    private func loadFriends() async {
        loading = true
        failure = nil
        needLogin = false
        defer { loading = false }
        do {
            friends = try await CoreModeClient.shared.douyinShareFriends()
        } catch {
            if error.isStaleAccount { return }
            let api = error as? CoreAPIError
            needLogin = api?.isNeedLogin ?? false
            failure = needLogin
                ? "登录抖音后可直接分享给好友和群聊"
                : "好友列表加载失败：\(userMessage(error))（仍可复制链接或系统分享）"
        }
    }

    private func send(to friend: DouyinShareFriend) {
        guard sendingId == nil else { return }
        sendingId = friend.id
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { sendingId = nil }
            do {
                let result = try await CoreModeClient.shared.shareDouyin(
                    videoId: card.id, friend: friend, note: trimmedNote)
                if result.ok {
                    sentIds.insert(friend.id)
                    note = ""
                    onToast(result.unconfirmed
                        ? "已分享给 \(friend.displayName)，结果待确认，请到私信查看"
                        : "已分享给 \(friend.displayName)")
                } else {
                    onToast("分享失败：\(result.message.isEmpty ? "抖音没有确认这次转发" : result.message)")
                }
            } catch {
                if error.isStaleAccount { return }
                if (error as? CoreAPIError)?.isNeedLogin == true {
                    needLogin = true
                    failure = "登录抖音后可直接分享给好友和群聊"
                }
                onToast("分享失败：\(userMessage(error))")
            }
        }
    }
}

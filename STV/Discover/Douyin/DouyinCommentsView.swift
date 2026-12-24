import SwiftUI
import UIKit

/// 评论区半屏 sheet（AppModalContainer，无小白条）：读/写/楼中楼回复/评论点赞/表情面板。
/// 写操作撞风控时走 `DouyinRiskPrompt` 引导验证，不假装发成功。
struct DouyinCommentsView: View {
    let mode: String
    let card: CoreMediaCard
    @ObservedObject var store: DouyinInteractionStore
    var onLogin: () -> Void

    @State private var comments: [CoreComment] = []
    @State private var pager = CursorPager()
    private var hasMore: Bool { pager.hasMore }
    @State private var loading = true
    private var loadingMore: Bool { pager.isLoadingMore }
    @State private var failed: String?
    @State private var canPost = true
    private var loadMoreFailure: String? { pager.loadMoreFailure }
    @State private var total: Int64?

    @State private var draft = ""
    @State private var sending = false
    /// 正在回复的对象（楼层 + 可选的楼中楼条目）。
    @State private var replyTarget: ReplyTarget?
    @State private var showEmotes = false
    @State private var emotePackages: [CoreEmotePackage] = []
    @State private var emotesFailed = false
    @FocusState private var inputFocused: Bool
    /// 不弹窗的小提示（评论点赞签名失败等）。
    @State private var notice: String?
    @State private var noticeToken = 0

    struct ReplyTarget: Equatable {
        var floorId: String
        var replyToReplyId: String
        var authorName: String
    }

    var body: some View {
        AppModalContainer(titleText, content: {
            content
        }, footer: {
            inputBar
        })
        .dsSheetChrome([.fraction(0.64), .large])
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DS.Space.page)
                    .padding(.vertical, 9)
                    .background(.black.opacity(0.78), in: Capsule())
                    .padding(.horizontal, 24)
                    .padding(.bottom, 84)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .task { await load(reset: true) }
        .alert(item: $store.riskPrompt) { prompt in
            riskAlert(prompt)
        }
    }

    private func flashNotice(_ text: String) {
        noticeToken += 1
        let token = noticeToken
        withAnimation(.easeOut(duration: 0.18)) { notice = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            guard noticeToken == token else { return }
            withAnimation(.easeIn(duration: 0.2)) { notice = nil }
        }
    }

    private var titleText: String {
        if let total, total > 0 {
            return "评论 · \(DouyinCount.text(total) ?? "\(total)")"
        }
        if let count = DouyinCount.text(card.commentCount) {
            return "评论 · \(count)"
        }
        return "评论"
    }

    @ViewBuilder
    private var content: some View {
        if loading, comments.isEmpty {
            ProgressView()
                .tint(STVTheme.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let failed, comments.isEmpty {
            VStack(spacing: DS.Space.s10) {
                Image(systemName: "text.bubble")
                    .font(.stv(28, weight: .semibold))
                    .foregroundStyle(STVTheme.tertiary)
                Text(failed)
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button {
                    DS.tick()
                    Task { await load(reset: true) }
                } label: {
                    Text("重试")
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.accentOnPrimary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(STVTheme.accentPrimary, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if comments.isEmpty {
            DSEmptyState("还没有评论", systemImage: "text.bubble",
                         message: "来发第一条评论吧。")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
                        DouyinCommentRow(
                            mode: mode, videoId: card.id, comment: comment,
                            onReply: { target in
                                replyTarget = target
                                inputFocused = true
                            },
                            onRisk: { store.riskPrompt = $0 },
                            onNotice: { flashNotice($0) }
                        )
                        // 分割线对齐正文左缘（头像 34 + 间距 10），末条后不画。
                        if index < comments.count - 1 {
                            Divider().opacity(0.35).padding(.leading, 44)
                        }
                    }
                    if let loadMoreFailure {
                        VStack(spacing: 8) {
                            Text("加载更多评论失败：\(loadMoreFailure)")
                                .font(.stv(12, weight: .medium))
                                .foregroundStyle(STVTheme.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                DS.tick()
                                Task { await load(reset: false) }
                            } label: {
                                Text("重试")
                                    .font(.stv(13, weight: .semibold))
                                    .foregroundStyle(STVTheme.accentOnPrimary)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 8)
                                    .background(STVTheme.accentPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                    } else if hasMore {
                        ProgressView()
                            .tint(STVTheme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .onAppear { Task { await load(reset: false) } }
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // MARK: 输入栏

    private var inputBar: some View {
        VStack(spacing: 8) {
            if showEmotes {
                emotePanel
            }
            if let replyTarget {
                HStack(spacing: 6) {
                    Text("回复 @\(replyTarget.authorName)")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        self.replyTarget = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(STVTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消回复")
                }
            }
            if !canPost {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.stv(13, weight: .semibold))
                    Text("这条暂时不能发评论，稍后再试。")
                        .font(.stv(12, weight: .medium))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button {
                        DS.tick()
                        onLogin()
                    } label: {
                        Text("去登录")
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(STVTheme.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack(spacing: 8) {
                Button {
                    DS.tick()
                    showEmotes.toggle()
                    if showEmotes { Task { await loadEmotes() } }
                } label: {
                    Image(systemName: showEmotes ? "keyboard" : "face.smiling")
                        .font(.stv(20, weight: .regular))
                        .foregroundStyle(STVTheme.secondary)
                        .frame(width: 36, height: 40)
                }
                .buttonStyle(.plain)
                .disabled(!canPost)
                .opacity(canPost ? 1 : 0.4)
                .accessibilityLabel("表情")

                TextField(canPost ? "说点什么…" : "暂时不能发评论", text: $draft, axis: .vertical)
                    .disabled(!canPost)
                    .font(.stv(14))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .submitLabel(.send)
                    .onSubmit { send() }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(STVTheme.glassBorder, lineWidth: 0.7))

                Button {
                    send()
                } label: {
                    if sending {
                        ProgressView().tint(STVTheme.accent)
                            .frame(width: 44, height: 40)
                    } else {
                        Text("发送")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(canSend ? STVTheme.accent : STVTheme.tertiary)
                            .frame(width: 44, height: 40)
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var canSend: Bool {
        canPost && !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var emotePanel: some View {
        Group {
            if emotePackages.isEmpty {
                Text(emotesFailed ? "表情加载失败" : "正在加载表情…")
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Space.s10) {
                        ForEach(emotePackages) { package in
                            if let emotes = package.emotes, !emotes.isEmpty {
                                Text(package.title)
                                    .font(.stv(11, weight: .semibold))
                                    .foregroundStyle(STVTheme.tertiary)
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                                                   count: package.text == true ? 4 : 8),
                                    spacing: 6
                                ) {
                                    ForEach(Array(emotes.enumerated()), id: \.offset) { pair in
                                        Button {
                                            draft += pair.element.text
                                        } label: {
                                            emoteCell(pair.element, isText: package.text == true)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 168)
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private func emoteCell(_ emote: CoreEmote, isText: Bool) -> some View {
        if isText || emote.url == nil {
            Text(emote.text)
                .font(.stv(13))
                .foregroundStyle(STVTheme.text)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if emote.url != nil {
            DouyinRemoteImage(rawURL: emote.url, contentMode: .fit,
                              maxPixelSize: CoverPixels.thumb) {
                Color.clear
            }
            .frame(width: 34, height: 34)
            .accessibilityLabel(emote.text)
        }
    }

    // MARK: 数据

    private func load(reset: Bool) async {
        let gen: Int
        if reset {
            loading = true
            failed = nil
            gen = pager.reset()
        } else {
            let start = pager.loadMoreFailure != nil ? pager.beginRetryLoadMore() : pager.beginLoadMore()
            guard let start else { return }
            gen = start.generation
        }
        defer { if gen == pager.generation { loading = false } }
        var cursor = reset ? "" : pager.cursor
        var replacing = reset
        while true {
            do {
                let page = try await CoreModeClient.shared.comments(
                    mode: mode, id: card.id, cursor: cursor)
                guard gen == pager.generation else { return }
                let incoming = page.items ?? []
                let outcome = pager.apply(
                    ids: incoming.map(\.id), nextCursor: page.nextCursor,
                    pageHasMore: (page.hasMore ?? !(page.nextCursor ?? "").isEmpty) && !incoming.isEmpty,
                    generation: gen, replacing: replacing)
                canPost = page.canPost ?? true
                if let value = page.total, value > 0 { total = value }
                switch outcome {
                case .stale: return
                case .continueLoading:
                    cursor = pager.cursor; replacing = false; continue
                case .duplicateLimit: return
                case .applied(let fresh):
                    let freshSet = Set(fresh)
                    let freshComments = incoming.filter { freshSet.contains($0.id) }
                    comments = replacing ? freshComments : comments + freshComments
                    return
                }
            } catch {
                _ = pager.fail(error, generation: gen, replacing: replacing)
                if error.isStaleAccount { return }
                if replacing || comments.isEmpty { failed = userMessage(error) }
                return
            }
        }
    }

    private func loadEmotes() async {
        guard emotePackages.isEmpty else { return }
        do {
            emotePackages = try await CoreModeClient.shared.emotes(mode: mode)
            emotesFailed = emotePackages.isEmpty
        } catch {
            if !error.isStaleAccount { emotesFailed = true }
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canPost, !text.isEmpty, !sending else { return }
        sending = true
        let target = replyTarget
        Task {
            defer { sending = false }
            do {
                let posted = try await CoreModeClient.shared.postComment(
                    mode: mode, id: card.id, text: text,
                    replyId: target?.floorId ?? "",
                    replyToReplyId: target?.replyToReplyId ?? ""
                )
                draft = ""
                replyTarget = nil
                showEmotes = false
                store.noteCommentPosted(card: card)
                if let target {
                    // 回复挂到对应楼层下（本地先显示，刷新后以内核为准）。
                    if let index = comments.firstIndex(where: { $0.id == target.floorId }) {
                        var floor = comments[index]
                        var replies = floor.replies ?? []
                        replies.append(CoreCommentReply(
                            id: posted.id, author: posted.author, avatar: posted.avatar,
                            replyTo: target.authorName, text: posted.text,
                            timeText: posted.timeText, location: posted.location,
                            likeCount: 0, liked: false, images: posted.images,
                            segments: posted.segments
                        ))
                        floor.replies = replies
                        floor.replyCount = max(floor.replyCount ?? 0, Int64(replies.count - 1)) + 1
                        comments[index] = floor
                        if let value = total { total = value + 1 }
                    }
                } else {
                    comments.insert(posted, at: 0)
                    if let value = total { total = value + 1 }
                }
            } catch {
                if error.isStaleAccount { return }
                // 不清空草稿、不假装成功：真过期/风控弹窗引导，
                // 其余失败小提示说清类别，不误报需要登录。
                switch await DouyinRiskPrompt.resolve(
                    error, actionName: "发评论", mode: mode) {
                case .prompt(let prompt): store.riskPrompt = prompt
                case .notice(let text): flashNotice(text)
                }
            }
        }
    }

    private func riskAlert(_ prompt: DouyinRiskPrompt) -> Alert {
        switch prompt.kind {
        case .verify:
            return Alert(
                title: Text(prompt.title),
                message: Text(prompt.message),
                primaryButton: .default(Text("去网页版抖音")) {
                    if let url = URL(string: "https://www.douyin.com/") {
                        UIApplication.shared.open(url)
                    }
                },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .login:
            return Alert(
                title: Text(prompt.title),
                message: Text(prompt.message),
                primaryButton: .default(Text("去登录")) { onLogin() },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .failed:
            return Alert(
                title: Text(prompt.title),
                message: Text(prompt.message),
                dismissButton: .default(Text("知道了"))
            )
        }
    }
}

// MARK: - 单条评论（含楼中楼）

private struct DouyinCommentRow: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    let mode: String
    let videoId: String
    let comment: CoreComment
    var onReply: (DouyinCommentsView.ReplyTarget) -> Void
    var onRisk: (DouyinRiskPrompt) -> Void
    var onNotice: (String) -> Void = { _ in }

    @State private var liked: Bool
    @State private var likeCount: Int64
    @State private var expandedReplies: [CoreCommentReply] = []
    @State private var repliesCursor = ""
    @State private var repliesHasMore = false
    @State private var loadingReplies = false
    @State private var didExpand = false

    init(mode: String, videoId: String, comment: CoreComment,
         onReply: @escaping (DouyinCommentsView.ReplyTarget) -> Void,
         onRisk: @escaping (DouyinRiskPrompt) -> Void,
         onNotice: @escaping (String) -> Void = { _ in }) {
        self.mode = mode
        self.videoId = videoId
        self.comment = comment
        self.onReply = onReply
        self.onRisk = onRisk
        self.onNotice = onNotice
        _liked = State(initialValue: comment.liked ?? false)
        _likeCount = State(initialValue: comment.likeCount ?? 0)
    }

    /// 展开后的列表与本地回复合并：自己刚发的回复挂在 comment.replies 上，
    /// 旧版展开态只看 expandedReplies，自己回复会消失。
    private var shownReplies: [CoreCommentReply] {
        guard didExpand else { return comment.replies ?? [] }
        var seen = Set<String>()
        var out: [CoreCommentReply] = []
        for reply in expandedReplies + (comment.replies ?? []) {
            let key = reply.id ?? "\(reply.author)|\(reply.text)|\(reply.timeText ?? "")"
            if seen.insert(key).inserted { out.append(reply) }
        }
        return out
    }

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s10) {
            avatar(comment.avatar, name: comment.author, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(comment.author)
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                    if comment.isAuthor == true {
                        badge("作者")
                    }
                    if comment.pinned == true {
                        badge("置顶")
                    }
                }
                commentText(comment.segments, fallback: comment.text)
                if let images = comment.images, !images.isEmpty {
                    commentImages(images)
                }
                HStack(spacing: 12) {
                    Text(metaText)
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                    Button {
                        onReply(.init(floorId: comment.id, replyToReplyId: "",
                                      authorName: comment.author))
                    } label: {
                        Text("回复")
                            .font(.stv(11, weight: .semibold))
                            .foregroundStyle(STVTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                repliesBlock
            }
            Spacer(minLength: 0)
            likeButton
        }
        .padding(.vertical, 12)
    }

    private var metaText: String {
        [comment.timeText, comment.location]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.stv(9.5, weight: .bold))
            .foregroundStyle(STVTheme.accent)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(STVTheme.accentSoft, in: Capsule())
    }

    private var likeButton: some View {
        Button {
            DS.tick()
            toggleLike()
        } label: {
            VStack(spacing: 1) {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.stv(15, weight: .regular))
                    .foregroundStyle(liked ? STVTheme.accent : STVTheme.tertiary)
                if let text = DouyinCount.text(likeCount) {
                    Text(text)
                        .font(.stv(10, weight: .medium))
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
            .frame(width: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("给评论点赞")
    }

    private func toggleLike() {
        let target = !liked
        liked = target
        likeCount = max(0, likeCount + (target ? 1 : -1))
        Task {
            do {
                try await CoreModeClient.shared.likeComment(
                    mode: mode, id: videoId, commentId: comment.id, like: target
                )
            } catch {
                // 旧账号的失败不回滚新账号界面上的点赞态、不弹提示。
                if error.isStaleAccount { return }
                liked = !target
                likeCount = max(0, likeCount + (target ? -1 : 1))
                // 先分类：真过期/风控才弹窗；签名/网络/普通失败（含已登录
                // 时撞的弱 need_login）静默回滚+人话小提示，不误报需要登录。
                switch await DouyinRiskPrompt.resolve(
                    error, actionName: "评论点赞", mode: mode) {
                case .prompt(let prompt): onRisk(prompt)
                case .notice(let text): onNotice(text)
                }
            }
        }
    }

    @ViewBuilder
    private var repliesBlock: some View {
        if !shownReplies.isEmpty || (comment.replyCount ?? 0) > 0 {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(shownReplies.enumerated()), id: \.offset) { pair in
                    replyRow(pair.element)
                }
                if !didExpand, (comment.replyCount ?? 0) > Int64(shownReplies.count) {
                    Button {
                        DS.tick()
                        Task { await expandReplies() }
                    } label: {
                        HStack(spacing: 4) {
                            if loadingReplies {
                                ProgressView().controlSize(.small)
                            }
                            Text("展开 \(comment.replyCount ?? 0) 条回复")
                                .font(.stv(12, weight: .semibold))
                                .foregroundStyle(STVTheme.accent)
                            Image(systemName: "chevron.down")
                                .font(.stv(9, weight: .bold))
                                .foregroundStyle(STVTheme.accent)
                        }
                    }
                    .buttonStyle(.plain)
                } else if didExpand, repliesHasMore {
                    Button {
                        DS.tick()
                        Task { await expandReplies() }
                    } label: {
                        HStack(spacing: 4) {
                            if loadingReplies {
                                ProgressView().controlSize(.small)
                            }
                            Text("更多回复")
                                .font(.stv(12, weight: .semibold))
                                .foregroundStyle(STVTheme.accent)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)
        }
    }

    private func replyRow(_ reply: CoreCommentReply) -> some View {
        HStack(alignment: .top, spacing: 8) {
            avatar(reply.avatar, name: reply.author, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(reply.author)
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                    if let replyTo = reply.replyTo, !replyTo.isEmpty {
                        Text("回复 @\(replyTo)")
                            .font(.stv(11))
                            .foregroundStyle(STVTheme.tertiary)
                            .lineLimit(1)
                    }
                }
                commentText(reply.segments, fallback: reply.text)
                if let images = reply.images, !images.isEmpty {
                    commentImages(images)
                }
                HStack(spacing: 12) {
                    if let time = reply.timeText, !time.isEmpty {
                        Text(time)
                            .font(.stv(11))
                            .foregroundStyle(STVTheme.tertiary)
                    }
                    Button {
                        onReply(.init(floorId: comment.id,
                                      replyToReplyId: reply.id ?? "",
                                      authorName: reply.author))
                    } label: {
                        Text("回复")
                            .font(.stv(11, weight: .semibold))
                            .foregroundStyle(STVTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func expandReplies() async {
        guard !loadingReplies else { return }
        loadingReplies = true
        defer { loadingReplies = false }
        do {
            let page = try await CoreModeClient.shared.commentReplies(
                mode: mode, id: videoId, replyId: comment.id,
                cursor: didExpand ? repliesCursor : ""
            )
            // 内核把二级回复放在 items（Comment 形态）里，映射回 Reply 形态展示。
            let fresh = (page.items ?? []).map { item in
                CoreCommentReply(
                    id: item.id, author: item.author, avatar: item.avatar,
                    replyTo: item.replyTo, text: item.text, timeText: item.timeText,
                    location: item.location, likeCount: item.likeCount,
                    liked: item.liked, images: item.images, segments: item.segments
                )
            }
            if didExpand {
                let known = Set(expandedReplies.compactMap(\.id))
                expandedReplies += fresh.filter { $0.id == nil || !known.contains($0.id ?? "") }
            } else {
                // 首展开把预览/本地回复并进来，不让已显示的回复被整页替换掉。
                var seen = Set<String>()
                expandedReplies = (fresh + (comment.replies ?? [])).filter { reply in
                    let key = reply.id ?? "\(reply.author)|\(reply.text)|\(reply.timeText ?? "")"
                    return seen.insert(key).inserted
                }
                didExpand = true
            }
            repliesCursor = page.nextCursor ?? ""
            repliesHasMore = (page.hasMore ?? !repliesCursor.isEmpty) && !fresh.isEmpty
        } catch {
            if !error.isStaleAccount {
                onRisk(DouyinRiskPrompt.from(error, actionName: "加载回复"))
            }
        }
    }

    // MARK: 小部件

    private func avatar(_ raw: String?, name: String, size: CGFloat) -> some View {
        DouyinRemoteImage(rawURL: raw, contentMode: .fill,
                          maxPixelSize: CoverPixels.thumb) {
            avatarFallback(name)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private func avatarFallback(_ name: String) -> some View {
        ZStack {
            Circle().fill(STVTheme.accentSoft)
            Text(String(name.prefix(1)))
                .font(.stv(13, weight: .bold))
                .foregroundStyle(STVTheme.accent)
        }
    }

    /// 评论正文：segments 里的表情码换成图片（内联用 Text 拼接图片附件）。
    private func commentText(_ segments: [CoreCommentSegment]?, fallback: String) -> some View {
        Group {
            if let segments, segments.contains(where: { $0.kind == "emote" && $0.url != nil }) {
                segments.reduce(Text("")) { partial, segment in
                    if segment.kind == "emote", let raw = segment.url,
                       let url = URL(string: raw) {
                        // AsyncImage 不能内联进 Text；表情图用占位图异步替换不可行，
                        // 这里退回显示表情码文本，保证不丢内容。
                        _ = url
                        return partial + Text(segment.text)
                    }
                    return partial + Text(segment.text)
                }
                .font(.stv(14))
                .foregroundStyle(STVTheme.text)
            } else {
                Text(fallback)
                    .font(.stv(14))
                    .foregroundStyle(STVTheme.text)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func commentImages(_ images: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 84), spacing: 6)],
                  alignment: .leading, spacing: 6) {
            ForEach(Array(images.prefix(9).enumerated()), id: \.offset) { pair in
                DouyinRemoteImage(rawURL: pair.element, contentMode: .fill,
                                  maxPixelSize: CoverPixels.poster) {
                    Rectangle().fill(STVTheme.card(opacity: cardOpacity))
                }
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

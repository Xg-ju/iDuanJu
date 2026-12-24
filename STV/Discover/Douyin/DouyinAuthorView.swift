import SwiftUI
import UIKit

/// 网格里的一张作品卡（精选/关注/历史/作者作品共用）：3:4 封面 + 角标 + 标题 + 作者/赞数。
struct DouyinGridCard: View {
    let card: CoreMediaCard
    var showsAuthor = true

    var body: some View {
        DSPosterCard(
            variant: .portrait,
            aspect: DS.Poster.aspect,
            title: card.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? card.title! : "无标题",
            subtitle: showsAuthor && !(card.author ?? "").isEmpty ? "@\(card.author ?? "")" : "",
            titleLines: 2,
            titleSize: 12,
            titleWeight: .medium,
            subtitleSize: 11,
            ink: .white.opacity(0.94),
            subInk: .white.opacity(0.55)
        ) {
            Rectangle()
                .fill(Color(white: 0.14))
                .overlay {
                    if card.isLiveCard {
                        // 直播卡多为横版封面：完整显示 + 上下模糊填充，不 fill 裁成特写。
                        ZStack {
                            CoverBackdrop(url: card.cover ?? "")
                                .saturation(1.15)
                                .brightness(0.03)
                            DouyinRemoteImage(rawURL: card.cover, contentMode: .fit,
                                              maxPixelSize: CoverPixels.poster) {
                                Color.clear
                            }
                        }
                    } else {
                        DouyinRemoteImage(rawURL: card.cover, contentMode: .fill,
                                          maxPixelSize: CoverPixels.poster) {
                            Color.clear
                        }
                    }
                }
                .clipped()
        } coverOverlay: {
            HStack(spacing: 4) {
                if card.isLiveCard {
                    badge("直播中", fill: Color(red: 1.0, green: 0.23, blue: 0.36))
                } else if card.isPhotosPost {
                    badge("图文 \(card.photoCount ?? 0)", fill: .black.opacity(0.55))
                }
                Spacer(minLength: 0)
                if let likes = DouyinCount.text(card.likeCount) {
                    HStack(spacing: 2) {
                        Image(systemName: "heart.fill")
                            .font(.stv(9, weight: .bold))
                        Text(likes)
                            .font(.stv(11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        } footer: {
            EmptyView()
        }
    }

    private func badge(_ text: String, fill: Color) -> some View {
        Text(text)
            .font(.stv(10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(fill, in: Capsule())
    }
}

/// 作者页：内核 `author:{secUID}` 伪频道——hero 是作者卡（头像/签名/粉丝/作品数/
/// 关注态都在 extra 里），items 是作品流。点作品进全屏流定位播放。
struct DouyinAuthorView: View {
    let mode: String
    let authorId: String
    let authorName: String
    let authorAvatar: String?
    @ObservedObject var store: DouyinInteractionStore
    var onPick: (CoreMediaCard, [CoreMediaCard]) -> Void
    var onLogin: () -> Void

    @State private var hero: CoreMediaCard?
    @State private var items: [CoreMediaCard] = []
    @State private var pager = CursorPager()
    @State private var loading = true
    private var loadingMore: Bool { pager.isLoadingMore }
    @State private var failed: String?
    private var loadMoreFailure: String? { pager.loadMoreFailure }
    @State private var liveShelf: [CoreMediaCard] = []
    @Environment(\.layoutMetrics) private var layout

    private var columns: [GridItem] { layout.posterGridItems(spacing: DS.Space.s10) }

    private var displayName: String {
        let name = hero?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? authorName : name
    }

    private var followed: Bool {
        if let known = store.authorFollowed[authorId] { return known }
        return hero?.extra?["followed"]?.boolValue ?? false
    }

    var body: some View {
        AppModalContainer(displayName, content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    worksSection
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
            .background(Color.black)
        })
        .dsSheetChrome([.fraction(0.8), .large])
        .task { await load(reset: true) }
        .alert(item: $store.riskPrompt) { prompt in
            riskAlert(prompt)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: DS.Space.s14) {
                avatarView
                VStack(alignment: .leading, spacing: 4) {
                    Text(displayName)
                        .font(.stv(17, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let handle = hero?.extra?["handle"]?.stringValue, !handle.isEmpty {
                        Text("抖音号：\(handle)")
                            .font(.stv(12))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    if let subtitle = hero?.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.stv(12))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }

            if let signature = hero?.extra?["signature"]?.stringValue,
               !signature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(signature)
                    .font(.stv(13))
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 22) {
                stat(value: hero?.extra?["following"]?.intValue, label: "关注")
                stat(value: hero?.extra?["followers"]?.intValue, label: "粉丝")
                stat(value: hero?.extra?["likes"]?.intValue, label: "获赞")
                stat(value: hero?.extra?["works"]?.intValue, label: "作品")
                Spacer(minLength: 0)
                followButton
            }

            if let live = liveShelf.first {
                Button {
                    DS.tick()
                    onPick(live, [live])
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.stv(12, weight: .bold))
                        Text("正在直播 · 进入直播间")
                            .font(.stv(13, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, DS.Space.page)
                    .frame(height: 36)
                    .background(Color(red: 1.0, green: 0.23, blue: 0.36), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
    }

    private func stat(value: Int64?, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(DouyinCount.text(value) ?? "—")
                .font(.stv(15, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.stv(11))
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    private var followButton: some View {
        Button {
            DS.tick()
            // 用作者卡本身走 interact：id=user:{secUID}，内核从 authorId 解关注对象。
            // hero 自带关注态先播种进 store，否则已关注者第一次点会被当成去关注。
            if let heroFollowed = hero?.extra?["followed"]?.boolValue {
                store.seedFollowed(authorId: authorId, followed: heroFollowed)
            }
            var card = hero ?? CoreMediaCard(
                source: mode, id: "user:\(authorId)", title: displayName,
                author: displayName, authorId: authorId
            )
            if (card.authorId ?? "").isEmpty { card.authorId = authorId }
            store.toggleFollow(mode: mode, card: card)
        } label: {
            Text(followed ? "已关注" : "关注")
                .font(.stv(14, weight: .semibold))
                .foregroundStyle(followed ? .white.opacity(0.85) : .white)
                .padding(.horizontal, 22)
                .frame(height: DS.Metric.menuHeight)
                .background(
                    followed ? Color.white.opacity(0.16)
                             : Color(red: 1.0, green: 0.23, blue: 0.36),
                    in: Capsule()
                )
                .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    private var avatarView: some View {
        DouyinRemoteImage(rawURL: hero?.cover ?? authorAvatar, contentMode: .fill,
                          maxPixelSize: CoverPixels.thumb) {
            avatarFallback
        }
        .frame(width: 64, height: 64)
        .clipShape(Circle())
        .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
    }

    private var avatarFallback: some View {
        ZStack {
            Circle().fill(STVTheme.accentSoft)
            Text(String(displayName.prefix(1)))
                .font(.stv(24, weight: .bold))
                .foregroundStyle(STVTheme.accent)
        }
    }

    @ViewBuilder
    private var worksSection: some View {
        if loading, items.isEmpty {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity)
                .padding(.top, 36)
        } else if let failed, items.isEmpty {
            DSEmptyState("作品加载失败", systemImage: "exclamationmark.triangle", message: failed,
                         actionTitle: "重试", onDark: true) {
                DS.tick()
                Task { await load(reset: true) }
            }
            .padding(.top, 8)
        } else if items.isEmpty {
            DSEmptyState("这位作者暂时没有公开作品", systemImage: "film.stack", compact: true, onDark: true)
                .padding(.top, 20)
        } else {
            LazyVGrid(columns: columns, spacing: DS.Space.s14) {
                ForEach(items, id: \.id) { card in
                    Button {
                        DS.tick()
                        onPick(card, items)
                    } label: {
                        DouyinGridCard(card: card, showsAuthor: false)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if card.id == items.suffix(8).first?.id {
                            Task { await load(reset: false) }
                        }
                    }
                }
            }
            if loadingMore {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else if let loadMoreFailure {
                VStack(spacing: 8) {
                    Text("加载更多失败：\(loadMoreFailure)")
                        .font(.stv(12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                    Button {
                        DS.tick()
                        Task { await load(reset: false) }
                    } label: {
                        Text("重试")
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }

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
                let page = try await CoreModeClient.shared.feed(
                    mode, channel: "author:\(authorId)", cursor: cursor, photos: true)
                guard gen == pager.generation else { return }
                if let heroCard = page.hero {
                    hero = heroCard
                    if let heroFollowed = heroCard.extra?["followed"]?.boolValue {
                        store.seedFollowed(authorId: authorId, followed: heroFollowed)
                    }
                }
                // 正在直播的 shelf 单独给入口，不混进作品网格也不丢弃。
                liveShelf = (page.shelves ?? []).flatMap { $0.items ?? [] }.filter(\.isLiveCard)
                let incoming = page.items ?? []
                let outcome = pager.apply(
                    ids: incoming.map(\.id), nextCursor: page.nextCursor,
                    pageHasMore: (page.hasMore ?? !(page.nextCursor ?? "").isEmpty) && !incoming.isEmpty,
                    generation: gen, replacing: replacing)
                switch outcome {
                case .stale: return
                case .continueLoading:
                    cursor = pager.cursor; replacing = false; continue
                case .duplicateLimit: return
                case .applied(let fresh):
                    let freshSet = Set(fresh)
                    let freshCards = incoming.filter { freshSet.contains($0.id) }
                    items = replacing ? freshCards : items + freshCards
                    return
                }
            } catch {
                if error.isStaleAccount {
                    _ = pager.fail(error, generation: gen, replacing: replacing)
                    return
                }
                _ = pager.fail(error, generation: gen, replacing: replacing)
                if replacing || items.isEmpty { failed = userMessage(error) }
                return
            }
        }
    }

    private func riskAlert(_ prompt: DouyinRiskPrompt) -> Alert {
        switch prompt.kind {
        case .verify:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                primaryButton: .default(Text("去网页版抖音")) {
                    if let url = URL(string: "https://www.douyin.com/") {
                        UIApplication.shared.open(url)
                    }
                },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .login:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                primaryButton: .default(Text("去登录")) { onLogin() },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .failed:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                dismissButton: .default(Text("知道了"))
            )
        }
    }
}

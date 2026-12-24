import SwiftUI

/// 从混合流 / 全局搜索 / 片库点开一条抖音作品的请求（fullScreenCover item）。
struct DouyinPlayerRequest: Identifiable {
    let id = UUID()
    var items: [CoreMediaCard]
    var startID: String
    var title: String = "抖音"
}

/// 抖音作品全屏播放页：复用发现页同一套竖滑流组件（DouyinSlideView +
/// DouyinPlayerPool + DouyinInteractionStore），互动/评论/作者/直播间/历史回写
/// 与抖音频道内完全一致，只是入口不在发现页。iOS 16 走手算吸附兜底。
struct DouyinPlayerSheet: View {
    let request: DouyinPlayerRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = DouyinInteractionStore()
    @StateObject private var authStore = DouyinAuthStore()
    @StateObject private var pool = DouyinPlayerPool(mode: "douyin")
    @State private var items: [CoreMediaCard]
    @State private var index: Int
    @State private var scrollID: String?
    @State private var dragOffset: CGFloat = 0
    @State private var toast: String?
    @State private var commentsCard: CoreMediaCard?
    @State private var authorTarget: AuthorTarget?
    @State private var liveCard: CoreMediaCard?
    @State private var showLogin = false
    @State private var searchKeyword: String?
    @State private var dismissChain = DismissChain()

    private struct AuthorTarget: Identifiable {
        var authorId: String
        var name: String
        var avatar: String?
        var id: String { authorId }
    }

    init(request: DouyinPlayerRequest) {
        self.request = request
        let usable = request.items.filter { !$0.id.hasPrefix("user:") && !$0.isLiveCard }
        _items = State(initialValue: usable)
        _index = State(initialValue: usable.firstIndex { $0.id == request.startID } ?? 0)
        _scrollID = State(initialValue: usable.first { $0.id == request.startID }?.id ?? usable.first?.id)
    }

    private var playbackAllowed: Bool {
        scenePhase == .active && commentsCard == nil && authorTarget == nil
            && liveCard == nil && !showLogin && searchKeyword == nil
    }

    var body: some View {
        GeometryReader { geo in
            let bottomPad = geo.safeAreaInsets.bottom
            ZStack(alignment: .top) {
                Color.black
                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "play.rectangle")
                            .font(.stv(28, weight: .light))
                            .foregroundStyle(.white.opacity(0.5))
                        Text("这条作品暂时打不开")
                            .font(.stv(15, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if #available(iOS 17.0, *) {
                    nativePager(bottomPad: bottomPad, safeTop: geo.safeAreaInsets.top)
                } else {
                    legacyPager(size: geo.size, bottomPad: bottomPad, safeTop: geo.safeAreaInsets.top)
                }
                topBar
                if let toast {
                    Text(toast)
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, DS.Space.page)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(.bottom, bottomPad + 72)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .background(Color.black.ignoresSafeArea())
        .task {
            pool.onSession = { card, session in store.apply(actions: session.actions, card: card) }
            pool.onFinished = { card in reportHistory(card: card, finished: true) }
            syncPlayback()
            await authStore.refresh(mode: "douyin")
        }
        .onDisappear {
            reportCurrentHistory()
            pool.teardownAll()
        }
        .compatOnChange(of: index) { _ in syncPlayback() }
        .compatOnChange(of: playbackAllowed) { allowed in
            if allowed { syncPlayback() } else { pool.pauseAll() }
        }
        .sheet(item: $commentsCard, onDismiss: { dismissChain.runPending() }) { card in
            DouyinCommentsView(mode: "douyin", card: card, store: store) {
                dismissChain.schedule { showLogin = true }
                commentsCard = nil
            }
        }
        .sheet(item: $authorTarget, onDismiss: { dismissChain.runPending() }) { target in
            DouyinAuthorView(
                mode: "douyin",
                authorId: target.authorId,
                authorName: target.name,
                authorAvatar: target.avatar,
                store: store,
                onPick: { card, works in
                    if card.isLiveCard {
                        dismissChain.schedule { liveCard = card }
                    } else {
                        dismissChain.schedule { openWorks(works, startAt: card) }
                    }
                    authorTarget = nil
                },
                onLogin: {
                    dismissChain.schedule { showLogin = true }
                    authorTarget = nil
                }
            )
        }
        .fullScreenCover(item: $liveCard, onDismiss: { dismissChain.runPending() }) { card in
            DouyinLiveRoomView(
                mode: "douyin",
                card: card,
                authStore: authStore,
                onLogin: {
                    dismissChain.schedule { showLogin = true }
                    liveCard = nil
                },
                onClose: { liveCard = nil }
            )
        }
        .sheet(isPresented: $showLogin) {
            if let platform = DiscoverPlatform.find("douyin") {
                CoreLoginSheet(platform: platform)
                    .onDisappear {
                        store.resetForAccountChange()
                        pool.teardownAll()
                        syncPlayback()
                        Task { await authStore.refresh(mode: "douyin") }
                    }
            }
        }
        .sheet(item: Binding(
            get: { searchKeyword.map { SearchKeywordBox(keyword: $0) } },
            set: { searchKeyword = $0?.keyword }
        )) { box in
            NavigationStack {
                GlobalSearchView(initialQuery: box.keyword)
                    .routes()
            }
            .dsSheetChrome([.fraction(0.8), .large])
        }
        .alert(item: $store.riskPrompt) { prompt in
            Alert(
                title: Text(prompt.title),
                message: Text(prompt.message),
                dismissButton: .default(Text("知道了"))
            )
        }
        .accessibilityIdentifier("screen.douyinPlayerSheet")
    }

    private struct SearchKeywordBox: Identifiable {
        var keyword: String
        var id: String { keyword }
    }

    private var topBar: some View {
        HStack(spacing: DS.Space.s10) {
            Button {
                DS.tick()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.stv(15, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")
            StageDPlatformBadge(platform: .douyin)
            Text(request.title)
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 5, y: 1)
                .lineLimit(1)
            Spacer(minLength: 0)
            if items.indices.contains(index) {
                Text("\(index + 1) / \(items.count)")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    @available(iOS 17.0, *)
    private func nativePager(bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(items, id: \.id) { card in
                    slideView(card: card, bottomPad: bottomPad, safeTop: safeTop)
                        .containerRelativeFrame(.vertical, alignment: .top)
                        .containerRelativeFrame(.horizontal)
                        .id(card.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrollID)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.always)
        .ignoresSafeArea()
        .onChange(of: scrollID) { _, id in
            guard let id, let at = items.firstIndex(where: { $0.id == id }) else { return }
            if at != index {
                reportHistory(card: items[index], finished: false)
                index = at
            }
        }
        .onAppear { syncPlayback() }
    }

    private func legacyPager(size: CGSize, bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        let height = max(size.height, 1)
        return ZStack {
            ForEach(visibleIndices, id: \.self) { i in
                slideView(card: items[i], bottomPad: bottomPad, safeTop: safeTop)
                    .frame(width: size.width, height: size.height)
                    .offset(y: CGFloat(i - index) * height + dragOffset)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 14)
                .onChanged { value in
                    let dy = value.translation.height
                    if (index == 0 && dy > 0) || (index == items.count - 1 && dy < 0) {
                        dragOffset = dy * 0.32
                    } else {
                        dragOffset = dy
                    }
                }
                .onEnded { value in
                    let predicted = value.predictedEndTranslation.height
                    var target = index
                    if predicted < -height * 0.22 {
                        target = min(index + 1, items.count - 1)
                    } else if predicted > height * 0.22 {
                        target = max(index - 1, 0)
                    }
                    if target != index { reportHistory(card: items[index], finished: false) }
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                        index = target
                        dragOffset = 0
                    }
                }
        )
        .onAppear { syncPlayback() }
    }

    private var visibleIndices: [Int] {
        guard !items.isEmpty else { return [] }
        let safe = min(max(index, 0), items.count - 1)
        return Array(max(0, safe - 1)...min(items.count - 1, safe + 1))
    }

    private func slideView(card: CoreMediaCard, bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        let isCurrent = items.indices.contains(index) && items[index].id == card.id
        return DouyinSlideView(
            card: card,
            mode: "douyin",
            active: isCurrent && playbackAllowed,
            bottomInset: bottomPad,
            topInset: safeTop + 60,
            store: store,
            pool: pool,
            onOpenComments: { commentsCard = card },
            onOpenAuthor: { openAuthor(card: card) },
            onOpenLive: { liveCard = card },
            onSearch: { keyword in searchKeyword = keyword },
            onDislike: { dislike(card: card) },
            onToast: { flash($0) }
        )
    }

    // MARK: 播放同步（与 DouyinFeedView.syncPlayback 同口径）

    private func syncPlayback() {
        guard items.indices.contains(index) else { return }
        let current = items[index]
        pool.prepare(card: current, level: .full)
        if items.indices.contains(index + 1) { pool.prepare(card: items[index + 1], level: .full) }
        if items.indices.contains(index + 2) { pool.prepare(card: items[index + 2], level: .sessionOnly) }
        if items.indices.contains(index - 1) { pool.prepare(card: items[index - 1], level: .full) }
        let keep = Set((index - 1...index + 2).compactMap {
            items.indices.contains($0) ? items[$0].id : nil
        })
        pool.prune(keeping: keep)
        if playbackAllowed {
            pool.activate(id: current.id)
        } else {
            pool.pauseAll()
        }
    }

    private func openWorks(_ works: [CoreMediaCard], startAt card: CoreMediaCard) {
        let usable = works.filter { !$0.id.hasPrefix("user:") && !$0.isLiveCard }
        guard !usable.isEmpty else { return }
        reportCurrentHistory()
        items = usable
        index = usable.firstIndex { $0.id == card.id } ?? 0
        scrollID = usable[index].id
        pool.teardownAll()
        syncPlayback()
    }

    private func openAuthor(card: CoreMediaCard) {
        guard let authorId = card.authorId, !authorId.isEmpty else {
            flash("这条没有作者信息")
            return
        }
        authorTarget = AuthorTarget(
            authorId: authorId,
            name: card.author ?? card.title ?? "抖音创作者",
            avatar: card.authorAvatar ?? (card.id.hasPrefix("user:") ? card.cover : nil)
        )
    }

    private func dislike(card: CoreMediaCard) {
        store.dislike(mode: "douyin", card: card) { ok in
            guard ok else { return }
            flash("已减少此类推荐")
            items.removeAll { $0.id == card.id }
            if items.isEmpty {
                dismiss()
                return
            }
            if index >= items.count { index = max(0, items.count - 1) }
            scrollID = items.indices.contains(index) ? items[index].id : nil
            syncPlayback()
        }
    }

    private func reportCurrentHistory() {
        guard items.indices.contains(index) else { return }
        reportHistory(card: items[index], finished: false)
    }

    private func reportHistory(card: CoreMediaCard, finished: Bool) {
        guard !card.isLiveCard else { return }
        let position = pool.position(of: card.id)
        let positionSec = finished ? Int(position.duration) : Int(position.position)
        guard finished || positionSec >= 2 else { return }
        Task {
            await CoreModeClient.shared.reportProgress(
                mode: "douyin", card: card,
                positionSec: positionSec,
                durationSec: Int(position.duration),
                finished: finished
            )
        }
    }

    @State private var toastToken = 0
    private func flash(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toastToken == token { withAnimation { toast = nil } }
        }
    }

}

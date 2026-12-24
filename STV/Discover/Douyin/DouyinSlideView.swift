import AVFoundation
import SwiftUI

/// 全屏流的一屏：视频/图文 + 右行动轨竖胶囊 + 底部作者文案。
/// 互动全部走 `DouyinInteractionStore` 的真接口（乐观更新+回滚），
/// 分享只做系统 ShareLink（不做私信/分享给好友）。
struct DouyinSlideView: View {
    let card: CoreMediaCard
    let mode: String
    /// 是否当前播放条（已含 tab 活跃/弹窗等外层条件）。
    let active: Bool
    let bottomInset: CGFloat
    @ObservedObject var store: DouyinInteractionStore
    @ObservedObject var pool: DouyinPlayerPool
    var onOpenComments: () -> Void
    var onOpenAuthor: () -> Void
    var onSearch: (String) -> Void
    var onDislike: () -> Void
    var onToast: (String) -> Void

    @State private var heartPop = false
    @State private var pausedByUser = false
    @State private var photoIndex = 0
    @State private var danmakuItems: [CoreDanmakuItem] = []
    @State private var danmakuLoadedFor: String?

    private var entry: DouyinPlayerPool.Entry? { pool.entry(card.id) }
    private var session: CorePlaySession? { entry?.session }
    private var state: DouyinInteractionState { store.state(for: card) }
    private var photos: [CoreSessionPhoto] { session?.photos ?? [] }
    private var isPhotos: Bool { card.isPhotosPost || !photos.isEmpty }
    private var isLive: Bool { card.isLiveCard || session?.isLive == true }

    private var authorText: String {
        let name = (session?.author ?? card.author ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "抖音创作者" : name
    }

    private var titleText: String {
        let text = (card.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "无标题" : text
    }

    private var avatarURL: URL? {
        let raw = session?.authorAvatar ?? card.authorAvatar
        guard let raw, !raw.isEmpty else { return nil }
        return URL(string: raw.hasPrefix("//") ? "https:" + raw : raw)
    }

    var body: some View {
        ZStack {
            Color.black
            coverPlaceholder
            mediaLayer
            topFade
            bottomFade
            if active, DouyinPrefs.danmakuEnabled, !danmakuItems.isEmpty {
                DouyinDanmakuOverlay(items: danmakuItems, time: pool.activeTime)
            }
            if !isPhotos {
                tapLayer
            }
            progressBar
            centerState
            if pool.holdRate != nil, active {
                Text("2x 倍速中")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.5), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 64)
                    .allowsHitTesting(false)
            }
            interactionRail
            infoBlock
            if heartPop {
                Image(systemName: "heart.fill")
                    .font(.stv(92, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
                    .transition(.scale(scale: 0.55).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .onChange(of: active) { isActive in
            if isActive {
                pausedByUser = false
                pool.resume(id: card.id)
            } else {
                pausedByUser = false
            }
        }
        .task(id: danmakuTaskKey) {
            await loadDanmakuIfNeeded()
        }
        .onOpenURL { url in
            handleTitleLink(url)
        }
    }

    // MARK: 媒体层

    @ViewBuilder
    private var mediaLayer: some View {
        if isPhotos, !photos.isEmpty {
            photosPager
        } else if let player = entry?.player {
            GeometryReader { geo in
                DouyinVideoSurface(player: player, gravity: videoGravity)
                    .offset(y: fitBias(in: geo.size))
            }
            .allowsHitTesting(false)
        }
    }

    private var videoGravity: AVLayerVideoGravity {
        let vertical = session?.isVertical ?? card.isVertical ?? true
        return vertical ? .resizeAspectFill : .resizeAspect
    }

    /// 横视频完整画面时视觉重心偏上（上留边 38%），与 1.0.54 骨架一致。
    private func fitBias(in container: CGSize) -> CGFloat {
        guard entry?.player != nil, videoGravity == .resizeAspect else { return 0 }
        guard container.height > container.width, container.width > 1 else { return 0 }
        guard let aspect = videoAspect, aspect > 0 else { return 0 }
        let screenAspect = container.width / container.height
        let fittedHeight = aspect > screenAspect ? container.width / aspect : container.height
        let slack = container.height - fittedHeight
        guard slack > 2 else { return 0 }
        return slack * (0.38 - 0.5)
    }

    private var videoAspect: Double? {
        if let ratio = session?.aspectRatio, ratio > 0 { return ratio }
        guard let raw = card.aspect?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        if raw.contains(":") {
            let parts = raw.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
            return parts[0] / parts[1]
        }
        return Double(raw)
    }

    /// 图文帖横滑：整屏图片 + 页码点；双击点赞挂在图片上（不挡横滑）。
    private var photosPager: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $photoIndex) {
                ForEach(Array(photos.enumerated()), id: \.offset) { pair in
                    AsyncImage(url: URL(string: pair.element.url)) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFit()
                        default:
                            ProgressView().tint(.white)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { doubleTapLike() }
                    .tag(pair.offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            if photos.count > 1 {
                HStack(spacing: 5) {
                    ForEach(photos.indices, id: \.self) { index in
                        Capsule()
                            .fill(.white.opacity(index == photoIndex ? 0.95 : 0.35))
                            .frame(width: index == photoIndex ? 14 : 5, height: 5)
                    }
                }
                .padding(.bottom, bottomInset + 86)
                .allowsHitTesting(false)
            }
            Text("\(photoIndex + 1)/\(photos.count)")
                .font(.stv(11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.black.opacity(0.45), in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, 58)
                .padding(.trailing, 12)
                .allowsHitTesting(false)
        }
    }

    private var coverPlaceholder: some View {
        GeometryReader { geo in
            Group {
                if let cover = card.cover, let url = URL(string: cover) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            LinearGradient(
                                colors: [Color(white: 0.16), Color(white: 0.05)],
                                startPoint: .top, endPoint: .bottom
                            )
                        }
                    }
                } else {
                    LinearGradient(
                        colors: [Color(white: 0.16), Color(white: 0.05)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            // 横视频留边时封面模糊铺底并压暗（宁暗勿亮），不做死黑。
            .scaleEffect(entry?.player == nil ? 1 : 1.14)
            .blur(radius: entry?.player == nil ? 0 : 26, opaque: true)
            .saturation(entry?.player == nil ? 1 : 0.9)
            .brightness(entry?.player == nil ? 0 : -0.34)
        }
        .allowsHitTesting(false)
    }

    /// 点击层压在互动栏下面：双击点赞、单击暂停、长按 2x。
    private var tapLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { doubleTapLike() }
            .onTapGesture {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                    guard !heartPop, active else { return }
                    pausedByUser.toggle()
                    if pausedByUser {
                        pool.pause(id: card.id)
                    } else {
                        pool.resume(id: card.id)
                    }
                }
            }
            .onLongPressGesture(minimumDuration: 0.45, pressing: { pressing in
                guard active else { return }
                pool.holdRate = pressing ? 2 : nil
            }, perform: {})
    }

    private func doubleTapLike() {
        DS.tick()
        if !isLive {
            store.likeFromDoubleTap(mode: mode, card: card)
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.62)) { heartPop = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.62) {
            withAnimation(.easeOut(duration: 0.24)) { heartPop = false }
        }
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule()
                    .fill(.white.opacity(0.9))
                    .frame(width: max(0, geo.size.width * CGFloat(pool.progress[card.id] ?? 0)))
            }
        }
        .frame(height: 2)
        .padding(.bottom, max(6, bottomInset - 4))
        .frame(maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .opacity(entry?.player == nil || isLive ? 0 : 1)
    }

    private var topFade: some View {
        LinearGradient(colors: [.black.opacity(0.55), .clear],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 140)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
    }

    private var bottomFade: some View {
        LinearGradient(colors: [.clear, .black.opacity(0.72)],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 300)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var centerState: some View {
        if let failed = pool.failed[card.id], entry == nil {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.stv(26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                Text(failed)
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                Button {
                    DS.tick()
                    pool.prepare(card: card)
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
        } else if pool.isLoading(card.id) {
            ProgressView().tint(.white)
        } else if pausedByUser, active {
            Image(systemName: "play.fill")
                .font(.stv(42, weight: .semibold))
                .foregroundStyle(.white.opacity(0.82))
                .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                .allowsHitTesting(false)
        }
    }

    // MARK: 右行动轨（竖胶囊宽 48，媒体变体材质）

    private var interactionRail: some View {
        VStack(spacing: 6) {
            avatarButton
            railButton(symbol: state.liked == true ? "heart.fill" : "heart",
                       tint: state.liked == true ? STVTheme.accent : .white,
                       count: state.likeCount,
                       label: "点赞") {
                guard !isLive else { onToast("直播间点赞暂未接入"); return }
                store.toggleLike(mode: mode, card: card)
            }
            railButton(symbol: "ellipsis.bubble.fill",
                       tint: .white,
                       count: state.commentCount,
                       label: "评论") {
                guard !isLive else { onToast("直播评论暂未接入"); return }
                onOpenComments()
            }
            railButton(symbol: state.collected == true ? "star.fill" : "star",
                       tint: state.collected == true ? STVTheme.accentWarm : .white,
                       count: state.collectCount,
                       label: "收藏") {
                guard !isLive else { onToast("直播间收藏暂未接入"); return }
                store.toggleCollect(mode: mode, card: card)
            }
            shareButton
            moreMenu
        }
        .padding(.vertical, 10)
        .frame(width: 48)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 12)
        .padding(.bottom, bottomInset)
    }

    private var avatarButton: some View {
        ZStack(alignment: .bottom) {
            Button {
                DS.tick()
                onOpenAuthor()
            } label: {
                Group {
                    if let avatarURL {
                        AsyncImage(url: avatarURL) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                avatarFallback
                            }
                        }
                    } else {
                        avatarFallback
                    }
                }
                .frame(width: 38, height: 38)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white.opacity(0.94), lineWidth: 1.6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看\(authorText)的主页")

            if state.followed != true {
                Button {
                    DS.tick()
                    store.toggleFollow(mode: mode, card: card)
                } label: {
                    Image(systemName: "plus")
                        .font(.stv(9, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(Color(red: 1.0, green: 0.23, blue: 0.36), in: Circle())
                        .overlay(Circle().stroke(.black.opacity(0.55), lineWidth: 1.4))
                }
                .buttonStyle(.plain)
                .offset(y: 8)
                .accessibilityLabel("关注\(authorText)")
            }
        }
        .padding(.bottom, 8)
    }

    private var avatarFallback: some View {
        ZStack {
            Circle().fill(LinearGradient(
                colors: [Color(white: 0.92), Color(white: 0.66)],
                startPoint: .top, endPoint: .bottom
            ))
            Text(String(authorText.prefix(1)))
                .font(.stv(16, weight: .bold))
                .foregroundStyle(.black.opacity(0.62))
        }
    }

    private func railButton(symbol: String, tint: Color, count: Int64?,
                            label: String, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            VStack(spacing: 1) {
                Image(systemName: symbol)
                    .font(.stv(26, weight: .regular))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 30)
                if let text = DouyinCount.text(count) {
                    Text(text)
                        .font(.stv(10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                        .lineLimit(1)
                }
            }
            .frame(width: 48, height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var shareButton: some View {
        if let url = shareURL {
            ShareLink(item: url) {
                VStack(spacing: 1) {
                    Image(systemName: "arrowshape.turn.up.right.fill")
                        .font(.stv(24, weight: .regular))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 30)
                    if let text = DouyinCount.text(state.shareCount) {
                        Text(text)
                            .font(.stv(10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    } else {
                        Text("分享")
                            .font(.stv(10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                }
                .frame(width: 48, height: 50)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("分享")
        }
    }

    private var shareURL: URL? {
        if card.id.hasPrefix("live:") {
            return URL(string: "https://live.douyin.com/\(card.id.dropFirst(5))")
        }
        if !card.id.isEmpty, card.id.allSatisfy(\.isNumber) {
            return URL(string: isPhotos
                ? "https://www.douyin.com/note/\(card.id)"
                : "https://www.douyin.com/video/\(card.id)")
        }
        return URL(string: "https://www.douyin.com/")
    }

    /// 更多：不感兴趣 / 关注开关 / 倍速 / 画质 / 弹幕开关。
    private var moreMenu: some View {
        Menu {
            if state.followed == true {
                Button(role: .destructive) {
                    store.toggleFollow(mode: mode, card: card)
                } label: {
                    Label("取消关注", systemImage: "person.badge.minus")
                }
            }
            if !isLive {
                Button(role: .destructive) {
                    onDislike()
                } label: {
                    Label("不感兴趣", systemImage: "eye.slash")
                }
            }
            Menu {
                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { value in
                    Button {
                        pool.rate = value
                        onToast("\(rateText(value)) 倍速")
                    } label: {
                        if pool.rate == value {
                            Label(rateText(value), systemImage: "checkmark")
                        } else {
                            Text(rateText(value))
                        }
                    }
                }
            } label: {
                Label("倍速 \(rateText(pool.rate))", systemImage: "gauge.with.dots.needle.33percent")
            }
            if let qualities = session?.qualities, qualities.count > 1 {
                Menu {
                    ForEach(qualities) { quality in
                        Button {
                            pool.switchQuality(card: card, quality: quality.id)
                            onToast("画质 \(quality.label)")
                        } label: {
                            if quality.active == true || entry?.quality == quality.id {
                                Label(quality.label, systemImage: "checkmark")
                            } else {
                                Text(quality.label)
                            }
                        }
                    }
                } label: {
                    Label("画质", systemImage: "rectangle.stack")
                }
            }
            Button {
                DouyinPrefs.danmakuEnabled.toggle()
                onToast(DouyinPrefs.danmakuEnabled ? "弹幕已开启" : "弹幕已关闭")
            } label: {
                Label(DouyinPrefs.danmakuEnabled ? "关闭弹幕" : "开启弹幕",
                      systemImage: "text.bubble")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.stv(20, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 48, height: 38)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多")
    }

    private func rateText(_ value: Float) -> String {
        value == value.rounded() ? "\(Int(value))x" : "\(value)x"
    }

    // MARK: 底部信息

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    DS.tick()
                    onOpenAuthor()
                } label: {
                    Text("@\(authorText)")
                        .font(.stv(15, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.4), radius: 5, y: 1)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                if isLive {
                    Text("直播中")
                        .font(.stv(10.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(red: 1.0, green: 0.23, blue: 0.36), in: Capsule())
                }
                if isPhotos {
                    Text("图文 · \(card.photoCount ?? Int64(photos.count))张")
                        .font(.stv(10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.6))
                }
            }

            Text(attributedTitle)
                .font(.stv(13.5))
                .foregroundStyle(.white.opacity(0.94))
                .shadow(color: .black.opacity(0.36), radius: 5, y: 1)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 6) {
                Image(systemName: "music.note")
                    .font(.stv(10, weight: .semibold))
                Text(musicText)
                    .font(.stv(11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white.opacity(0.86))
            .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .padding(.trailing, 78) // 给右行动轨让位
        .padding(.bottom, bottomInset)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private var musicText: String {
        if isLive {
            let viewers = card.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return viewers.isEmpty ? "直播中" : viewers
        }
        if let total = card.totalEpisodes, total > 1 {
            return "第 \(card.episode ?? 1) 集 / 共 \(total) 集 · 原声"
        }
        let subtitle = (session?.subtitle ?? card.subtitle ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return subtitle.isEmpty ? "原声" : subtitle
    }

    /// 文案里的 #话题 / @用户 做成可点链接（话题→搜索，@→搜该用户）。
    private var attributedTitle: AttributedString {
        var result = AttributedString(titleText)
        let pattern = #"#[^\s#@]+|@[^\s#@]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
        let nsText = titleText as NSString
        for match in regex.matches(in: titleText, range: NSRange(location: 0, length: nsText.length)) {
            let token = nsText.substring(with: match.range)
            guard let range = Range(match.range, in: titleText),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            let keyword = String(token.dropFirst())
            var encoded = CharacterSet.urlQueryAllowed
            encoded.remove(charactersIn: "&=+")
            let query = keyword.addingPercentEncoding(withAllowedCharacters: encoded) ?? keyword
            result[lower..<upper].link = URL(string: "aidenk-douyin://search?q=\(query)")
            result[lower..<upper].font = .stv(13.5, weight: .semibold)
            result[lower..<upper].foregroundColor = .white
        }
        return result
    }

    private func handleTitleLink(_ url: URL) {
        guard url.scheme == "aidenk-douyin",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = components.queryItems?.first(where: { $0.name == "q" })?.value,
              !query.isEmpty else { return }
        onSearch(query)
    }

    // MARK: 弹幕

    private var danmakuTaskKey: String {
        "\(card.id)|\(active)|\(session?.danmaku?.supported == true)"
    }

    private func loadDanmakuIfNeeded() async {
        guard active, !isLive, !isPhotos,
              session?.danmaku?.supported == true,
              (session?.danmaku?.mode ?? "vod") == "vod",
              danmakuLoadedFor != card.id else { return }
        danmakuLoadedFor = card.id
        if let items = try? await CoreModeClient.shared.danmaku(mode: mode, id: card.id) {
            danmakuItems = items.sorted { $0.timeSec < $1.timeSec }
        }
    }
}

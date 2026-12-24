import Combine
import SwiftUI

enum HomeFmt {
    /// 次要信息：类型（最多两个标签）· 集数 / 热度；长视频是时长 · 观看。
    static func meta(_ s: HGSeries) -> String {
        if s.source.isLongVideo { return Fmt.meta(s) }
        let genres = s.tags.prefix(2).joined(separator: " · ")
        let parts = [genres.isEmpty ? nil : genres, s.episodeCount > 0 ? "\(s.episodeCount)集" : nil].compactMap { $0 }
        return parts.isEmpty ? Fmt.meta(s) : parts.joined(separator: " · ")
    }
    /// 右下角小角标：「更新至 N 集」/「全 N 集」/ 长视频时长。
    static func progress(_ s: HGSeries) -> String? {
        if let sub = s.subtitle, sub.contains("更新至") || sub.hasPrefix("全") { return sub }
        if s.source.isLongVideo { return s.duration > 0 ? Fmt.clock(s.duration) : nil }
        return s.episodeCount > 0 ? "全\(s.episodeCount)集" : nil
    }
    /// 卡片标题下副标题：集数/时长只在封面角标出现一次，这里只给类型与热度；
    /// 无类型无热度时回退片源名，保证每张卡都有副标题行、规格等高。
    static func cardMeta(_ s: HGSeries) -> String {
        let genres = s.tags.prefix(2).joined(separator: " · ")
        let heat = s.playCount > 0 ? DS.count(s.playCount) + (s.source.isLongVideo ? "观看" : "热度") : nil
        let parts = [genres.isEmpty ? nil : genres, heat].compactMap { $0 }
        return parts.isEmpty ? s.source.label : parts.joined(separator: " · ")
    }
}

/// 首页分区标题：与全站统一走 DSSectionHeader（星星+手绘下划线）。
struct HomeSectionHeader<Trailing: View>: View {
    let title: String
    var note: String? = nil
    var inset: CGFloat = DS.Space.page
    @ViewBuilder var trailing: Trailing
    var body: some View {
        DSSectionHeader(title: title, note: note, inset: inset) { trailing }
    }
}

extension HomeSectionHeader where Trailing == EmptyView {
    init(title: String, note: String? = nil, inset: CGFloat = DS.Space.page) {
        self.title = title; self.note = note; self.inset = inset; self.trailing = EmptyView()
    }
}

/// 分类条：未选中 17pt 次要色，选中 20pt 粗体 + 品牌色短条（随选中项滑动）；点击或翻页时选中项自动滚到居中。
struct HomeChannelBar<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let label: (T) -> String
    var ink: Color = .white
    var horizontalPadding: CGFloat = 20
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .lastTextBaseline, spacing: 22) {
                    ForEach(items, id: \.self) { it in
                        let on = it == selection
                        // Do NOT wrap `selection = it` in `withAnimation`: `TabView(.page)` (`UIPageViewController`)
                        // otherwise sweeps & synchronously instantiates every intermediate page on the main thread.
                        Button { if !on { DS.tick(); selection = it } } label: {
                            UnderlineTabLabel(title: label(it), on: on, ink: ink, inkOff: STVTheme.secondary)
                                .frame(minHeight: 40, alignment: .bottom)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(it).accessibilityIdentifier("home.channel.\(label(it))")
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .animation(DS.motion(DS.select, reduce: reduceMotion), value: selection)
                .animation(DS.motion(DS.select, reduce: reduceMotion), value: items)
            }
            .accessibilityIdentifier("home.channels")
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.93),
                                         .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            .compatOnChange(of: selection) { it in withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { proxy.scrollTo(it, anchor: .center) } }
            .compatOnChange(of: items) { _ in proxy.scrollTo(selection, anchor: .center) }
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
        }
        .frame(height: 40)
    }
}

/// Mixed Top-Bar supporting both standalone tabs and Telegram-style Folder tabs + long-press context menus.
struct HomeTopChannelBar<SourceMenu: View, FolderMenu: View>: View {
    let entries: [HomeTopEntry]
    let activeSource: HomeSource
    var horizontalPadding: CGFloat = 20
    let isUnlocked: (HomeFolder) -> Bool
    let onSelectSource: (HomeSource) -> Void
    let onSelectFolder: (HomeFolder, [HomeSource]) -> Void
    @ViewBuilder let sourceMenu: (HomeSource) -> SourceMenu
    @ViewBuilder let folderMenu: (HomeFolder, [HomeSource]) -> FolderMenu
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeToken: String {
        for entry in entries {
            switch entry {
            case .source(let s) where s == activeSource:
                return entry.token
            case .folder(let f, let members) where isUnlocked(f) && members.contains(activeSource):
                return entry.token
            default:
                continue
            }
        }
        return entries.first?.token ?? ""
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .lastTextBaseline, spacing: 20) {
                    ForEach(entries) { entry in
                        let on = entry.token == activeToken
                        switch entry {
                        case .source(let s):
                            sourceTabButton(s, token: entry.token, on: on)

                        case .folder(let f, let members):
                            folderTabButton(f, members: members, token: entry.token, on: on)
                        }
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .animation(DS.motion(DS.select, reduce: reduceMotion), value: activeToken)
            }
            .accessibilityIdentifier("home.channels")
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.93),
                                         .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            .compatOnChange(of: activeToken) { tok in
                guard !tok.isEmpty else { return }
                withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { proxy.scrollTo(tok, anchor: .center) }
            }
            .onAppear {
                if !activeToken.isEmpty { proxy.scrollTo(activeToken, anchor: .center) }
            }
        }
        .frame(height: 40)
    }

    @ViewBuilder
    private func sourceTabButton(_ s: HomeSource, token: String, on: Bool) -> some View {
        let base = Button { onSelectSource(s) } label: {
            UnderlineTabLabel(title: s.label, on: on, ink: STVTheme.text, inkOff: STVTheme.secondary)
                .frame(minHeight: 40, alignment: .bottom)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(token)
        .accessibilityIdentifier("home.channel.\(s.label)")
        .accessibilityAddTraits(on ? .isSelected : [])
        // On iOS 16, `.contextMenu` on Buttons inside a horizontal ScrollView competes with tap recognition
        // and re-evaluates all menus on every scroll/tab change, causing taps to drop and frame drops.
        if #available(iOS 17.0, *) {
            base.contextMenu { sourceMenu(s) }
        } else {
            base
        }
    }

    @ViewBuilder
    private func folderTabButton(_ f: HomeFolder, members: [HomeSource], token: String, on: Bool) -> some View {
        let lockedNow = f.locked && !isUnlocked(f)
        let base = Button { onSelectFolder(f, members) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: HomeTopEntry.sfSymbol(for: f.icon, locked: lockedNow))
                    .font(.stv(on ? 14 : DS.FontSize.chipSmall, weight: .semibold))
                    .foregroundStyle(on ? STVTheme.accent : STVTheme.secondary)
                UnderlineTabLabel(title: f.name, on: on, ink: STVTheme.text, inkOff: STVTheme.secondary)
                Text(lockedNow ? "锁" : "\(members.count)")
                    .font(.stv(10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(on ? STVTheme.onAccent : STVTheme.secondary)
                    .padding(.horizontal, 5.5).padding(.vertical, 2)
                    .background(on ? STVTheme.accent : STVTheme.glass, in: Capsule())
                    .offset(y: -2)
            }
            .frame(minHeight: 40, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(token)
        .accessibilityIdentifier("home.folder.\(f.name)")
        .accessibilityAddTraits(on ? .isSelected : [])
        if #available(iOS 17.0, *) {
            base.contextMenu { folderMenu(f, members) }
        } else {
            base
        }
    }
}

struct HomeFolderEditorSheet: View {
    let initialFolder: HomeFolder?
    var seedSourceKey: String? = nil
    let allSources: [HomeSource]
    let onSave: (HomeFolder) -> Void
    var onDissolve: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var icon: String = "folder"
    @State private var locked: Bool = false
    @State private var selectedKeys: [String] = []
    @State private var filterText: String = ""

    private static let iconChoices: [(key: String, sf: String, label: String)] = [
        ("folder", "folder.fill", "默认"),
        ("bolt", "bolt.fill", "短剧"),
        ("film", "film.fill", "影视"),
        ("server", "server.rack", "采集"),
        ("sparkles", "sparkles", "精选"),
        ("tv", "tv.fill", "剧场"),
        ("flame", "flame.fill", "热播"),
    ]

    init(
        initialFolder: HomeFolder?,
        seedSourceKey: String? = nil,
        allSources: [HomeSource],
        onSave: @escaping (HomeFolder) -> Void,
        onDissolve: (() -> Void)? = nil
    ) {
        self.initialFolder = initialFolder
        self.seedSourceKey = seedSourceKey
        self.allSources = allSources.filter { $0 != .discoverEmpty }
        self.onSave = onSave
        self.onDissolve = onDissolve
        _name = State(initialValue: initialFolder?.name ?? "")
        _icon = State(initialValue: initialFolder?.icon ?? "folder")
        _locked = State(initialValue: initialFolder?.locked ?? false)
        if let f = initialFolder {
            _selectedKeys = State(initialValue: f.sourceKeys)
        } else if let seed = seedSourceKey {
            _selectedKeys = State(initialValue: [seed])
        } else {
            _selectedKeys = State(initialValue: [])
        }
    }

    private var filteredCandidates: [HomeSource] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return allSources }
        return allSources.filter {
            $0.label.localizedCaseInsensitiveContains(q)
                || $0.rawLabel.localizedCaseInsensitiveContains(q)
                || $0.categoryTag.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        DSSheet(initialFolder == nil ? "新建文件夹" : "编辑文件夹", subtitle: "已选 \(selectedKeys.count) 个片源 · 点击勾选加入分组") {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("文件夹名称与图标")
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(STVTheme.secondary)
                        DSTextField("输入分组名称（如：短剧、影视、私密）", text: $name, icon: "folder")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Self.iconChoices, id: \.key) { item in
                                    let on = icon == item.key
                                    Button {
                                        DS.tick()
                                        icon = item.key
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: item.sf).font(.stv(DS.FontSize.chipSmall, weight: .semibold))
                                            Text(item.label).font(.stv(DS.FontSize.chipSmall, weight: on ? .bold : .medium))
                                        }
                                        .foregroundStyle(on ? STVTheme.onAccent : STVTheme.secondary)
                                        .padding(.horizontal, DS.Space.md).frame(height: 32)
                                        .background(on ? STVTheme.accent : STVTheme.glass, in: Capsule())
                                    }
                                    .buttonStyle(PressScale())
                                }
                            }
                        }
                        DSToggleRow("Face ID 隐私锁定", isOn: $locked, icon: "lock.fill", subtitle: "开启后切入该文件夹需先通过生物识别验证")
                    }
                    .padding(14)
                    .dsCard(DS.Radius.lg)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("选择包含的片源（\(selectedKeys.count)/\(allSources.count)）")
                                .font(.stv(13, weight: .semibold))
                                .foregroundStyle(STVTheme.secondary)
                            Spacer()
                            if !selectedKeys.isEmpty {
                                Button("清空已选") { selectedKeys.removeAll() }
                                    .font(.stv(12, weight: .medium))
                                    .foregroundStyle(STVTheme.secondary)
                            }
                        }
                        if allSources.count > 6 {
                            DSTextField("搜索片源名称…", text: $filterText, icon: "magnifyingglass")
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredCandidates.enumerated()), id: \.element.key) { idx, item in
                                let checked = selectedKeys.contains(item.key)
                                Button {
                                    DS.tick()
                                    if let pos = selectedKeys.firstIndex(of: item.key) {
                                        selectedKeys.remove(at: pos)
                                    } else {
                                        selectedKeys.append(item.key)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .font(.stv(19, weight: .semibold))
                                            .foregroundStyle(checked ? STVTheme.accent : STVTheme.tertiary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.label)
                                                .font(.stv(15, weight: checked ? .semibold : .regular))
                                                .foregroundStyle(STVTheme.text)
                                            Text(item.categoryTag)
                                                .font(.stv(DS.FontSize.footnote))
                                                .foregroundStyle(STVTheme.secondary)
                                        }
                                        Spacer()
                                        if let otherFolder = SourceGate.shared.folderContaining(item.key),
                                           otherFolder.id != initialFolder?.id {
                                            Text("已在「\(otherFolder.name)」")
                                                .font(.stv(11))
                                                .foregroundStyle(STVTheme.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 14).frame(minHeight: 48)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if idx < filteredCandidates.count - 1 {
                                    Hairline().padding(.leading, 44)
                                }
                            }
                        }
                        .dsCard(DS.Radius.lg)
                    }

                    if let onDissolve, initialFolder != nil {
                        Button(role: .destructive) {
                            onDissolve()
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "trash")
                                Text("解散此文件夹（保留全部片源插件）")
                            }
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(DSTone.danger)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(DSTone.dangerSoft, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                        }
                        .buttonStyle(PressScale())
                    }
                }
                .padding(.horizontal, DS.Space.page).padding(.top, DS.Space.pageTop).padding(.bottom, DS.Space.pageBottom)
            }
        } footer: {
            DSSheetFooter {
                Button {
                    guard !selectedKeys.isEmpty else { return }
                    let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "精选分组" : name
                    let folder = HomeFolder(
                        id: initialFolder?.id ?? "new",
                        name: finalName,
                        icon: icon,
                        sourceKeys: selectedKeys,
                        lastActiveKey: initialFolder?.lastActiveKey ?? selectedKeys.first,
                        locked: locked
                    )
                    onSave(folder)
                    dismiss()
                } label: {
                    PillButtonLabel(title: selectedKeys.isEmpty ? "请至少勾选 1 个片源" : "保存文件夹（\(selectedKeys.count)）", expand: true)
                }
                .buttonStyle(PressScale())
                .disabled(selectedKeys.isEmpty)
            }
        }
        .dsSheetChrome([.fraction(0.46), .large])
    }
}

/// 竖海报 hero：整块用当前海报模糊做底，左侧完整 3:4 竖海报（不裁成横图），
/// 右侧榜单名、片名、标签/集数/热度、简介或主演，以及「查看详情」。横滑切换，右上指示点。
/// 长视频站点（横版封面）同一布局里海报区按 16:9 显示在上方。
struct PosterHero: View {
    @Environment(\.zoomNS) private var ns
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.homeHeader) private var header
    @Environment(\.rootTabActive) private var rootTabActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var library = LibraryStore.shared
    let board: String
    let picks: [HGSeries]
    @Binding var index: Int

    private var isTablet: Bool { layout.tier != .compact }
    private var corner: CGFloat { isTablet ? 24 : 22 }

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(picks.enumerated()), id: \.element.id) { i, s in
                Group {
                    if isTablet {
                        tabletPage(s, rank: i + 1)
                    } else {
                        page(s, rank: i + 1)
                    }
                }
                .tag(i)
                .accessibilityIdentifier("home.hero.page.\(i)")
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        // Same card height for every source so switching pages never makes the top jump.
        .frame(height: height)
        .background { backdrop }
        .overlay(alignment: .bottomTrailing) { dots }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
        // Shadow of a plain shape behind the card: radius stays inside horizontal pagePadding so the pager never clips it.
        .background { RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color.black.shadow(.drop(color: .black.opacity(isTablet ? 0.20 : 0.22), radius: isTablet ? 14 : 15, y: isTablet ? 8 : 14))).padding(1) }
        // Auto-advance only when visible on screen and foregrounded; off-screen sources stay completely idle.
        // picks 变少（刷新/切分类）时 index 可能越界，TabView 会整块空白到自动轮播为止；立即夹回。
        .compatOnChange(of: picks.count) { count in
            if index >= count { index = max(0, count - 1) }
        }
        .onAppear {
            if index >= picks.count { index = max(0, picks.count - 1) }
        }
        .task(id: "\(picks.count)-\(index)-\(canAutoAdvance)") {
            guard canAutoAdvance else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(DS.motion(.easeInOut(duration: 0.5), reduce: reduceMotion)) { index = (index + 1) % picks.count }
        }
    }

    private var canAutoAdvance: Bool {
        picks.count > 1 && Self.autoAdvance && scenePhase == .active && rootTabActive && (!header.active || header.pageVisible)
    }

    /// `.hero`: 14 pt padding around a DS.Poster.standard poster (landscape sites: DS.Poster.Wide.standard).
    private static let pad: CGFloat = 14
    private static let posterHeight: CGFloat = DS.Poster.standard.height
    private static let landscapeHeight: CGFloat = pad + 99 + pad + 62
    private static let portraitHeight: CGFloat = pad + posterHeight + pad
    private var height: CGFloat {
        if layout.tier == .expanded { return 286 }
        if layout.tier == .medium { return 228 }
        return landscape ? Self.landscapeHeight : Self.portraitHeight
    }
    /// DEBUG `STV_HERO_STILL=1` (UI tests) disables auto-advance so taps never race a page change.
    static var autoAdvance: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["STV_HERO_STILL"] == "1" { return false }
        #endif
        return true
    }
    private var landscape: Bool { picks.first?.isLandscapeCover ?? false }

    /// Poster colours: the current cover blurred + 3-layer cinema vignette scrim.
    private var backdrop: some View {
        let url = picks.indices.contains(index) ? picks[index].cover : ""
        return ZStack {
            Color(red: 0.09, green: 0.10, blue: 0.12)
            CoverBackdrop(url: url).opacity(isTablet ? 0.92 : 0.90)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(isTablet ? 0.16 : 0.18), location: 0),
                    .init(color: .black.opacity(isTablet ? 0.42 : 0.45), location: 0.55),
                    .init(color: .black.opacity(isTablet ? 0.76 : 0.62), location: 1),
                ],
                startPoint: .topTrailing,
                endPoint: .bottomLeading
            )
        }
        .allowsHitTesting(false)
    }

    private func kicker(_ rank: Int) -> String { board.isEmpty ? "TOP \(rank)" : "\(board) · TOP \(rank)" }

    /// 简介行：HGSeries 无 desc 字段，用主演（无则作者/标签）填实 hero 信息区。
    private func introLine(_ s: HGSeries) -> String? {
        if !s.actors.isEmpty { return "主演 " + s.actors.prefix(4).joined(separator: " / ") }
        if let a = s.author, !a.isEmpty { return a }
        return DS.genres(s, 3)
    }

    private func playTitle(_ s: HGSeries) -> String {
        if let p = library.progress(for: s) { return "继续看第 \(p.episodeNumber) 集" }
        return "立即播放"
    }

    /// 播放按钮：强调色实心 + 续播集数文案，底部带观看进度条。
    private func playButton(_ s: HGSeries, height: CGFloat = 38) -> some View {
        let prog = library.progress(for: s)
        let title = playTitle(s)
        return NavigationLink(value: Route.play(s, prog?.episodeIndex ?? 0)) {
            HStack(spacing: 6) {
                Image(systemName: "play.fill").font(.stv(12, weight: .bold))
                Text(title).font(.stv(14, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(STVTheme.onAccent)
            .padding(.horizontal, DS.Space.page)
            .frame(height: height)
            .background(STVTheme.accent, in: Capsule())
            .overlay(alignment: .bottomLeading) {
                if let p = prog, p.fraction > 0.01 {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Color.white.opacity(0.25)
                            Color.white.frame(width: g.size.width * CGFloat(min(max(p.fraction, 0.06), 1)))
                        }
                    }
                    .frame(height: 3)
                    .clipShape(Capsule())
                    .padding(.horizontal, 10)
                    .padding(.bottom, 3)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale(scale: 0.97))
        .accessibilityLabel(title)
        .accessibilityIdentifier("home.hero.play")
    }

    private func detailButton(_ s: HGSeries, height: CGFloat = 38) -> some View {
        NavigationLink(value: Route.series(s)) {
            Text("查看详情")
                .font(.stv(DS.FontSize.chip, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: height)
                .ymControlSurface(Capsule(style: .continuous), onMedia: true, floating: true)
                .contentShape(Capsule())
        }
        .buttonStyle(PressScale(scale: 0.96))
    }

    /// Hero 手绘装饰：榜单名旁四角星 + 封面手绘框（旧样式恢复）。
    private func kickerRow(_ rank: Int, size: CGFloat) -> some View {
        HStack(spacing: 5) {
            YMDoodleSparkle().fill(STVTheme.accent).frame(width: size - 1, height: size - 1)
                .rotationEffect(.degrees(-10)).accessibilityHidden(true)
            Text(kicker(rank)).font(.stv(size, weight: .heavy)).tracking(0.6)
                .foregroundStyle(STVTheme.accent).lineLimit(1)
        }
    }

    private func wobblyCover(_ s: HGSeries) -> some View {
        YMWobblyFrame(seed: UInt64(abs(s.id.hashValue) % 97 + 11), inset: -2)
            .stroke(Color.white.opacity(0.45), lineWidth: 1.35)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// 平板 hero：封面贴左，右侧榜单名/片名/meta/简介 + 播放/详情/收藏，不再中间留空。
    private func tabletPage(_ s: HGSeries, rank: Int) -> some View {
        let fav = library.isFavorite(s)
        let expanded = layout.tier == .expanded
        let posterSize = landscape ? DS.Poster.Wide.large(layout.tier) : DS.Poster.large(layout.tier)

        return HStack(alignment: .center, spacing: expanded ? 28 : 20) {
            NavigationLink(value: Route.series(s)) {
                CoverView(url: s.cover, corner: DS.Radius.lg, maxPixelSize: landscape ? CoverPixels.wide : CoverPixels.poster)
                    .dsPosterFrame(posterSize)
                    .overlay(alignment: .bottomTrailing) {
                        if let e = DS.episodes(s) { HomeBadge(text: e).padding(6) }
                    }
                    .shadow(color: .black.opacity(0.42), radius: 18, y: 10)
                    .overlay { wobblyCover(s) }
                    .continuityZoomSource(s.id, in: ns)
                    .accessibilityIdentifier("home.hero.cover")
            }
            .buttonStyle(PressScale(scale: 0.98))

            VStack(alignment: .leading, spacing: 0) {
                kickerRow(rank, size: 12)
                Text(s.title)
                    .font(.stv(expanded ? 28 : 23, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                // 集数只在封面角标出现一次，meta 只留类型与热度。
                let meta = HomeFmt.cardMeta(s)
                Text(meta)
                    .font(.stv(DS.FontSize.chip, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .padding(.top, 8)
                if let intro = introLine(s) {
                    Text(intro)
                        .font(.stv(DS.FontSize.chipSmall))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(2)
                        .padding(.top, 4)
                }
                Spacer(minLength: 14)
                HStack(spacing: 10) {
                    playButton(s, height: 44)
                    detailButton(s, height: 44)
                    Button { DS.tick(); library.toggleFavorite(s) } label: {
                        Image(systemName: fav ? "heart.fill" : "heart")
                            .font(.stv(16, weight: .semibold))
                            .foregroundStyle(fav ? STVTheme.favorite : .white)
                            .frame(width: 44, height: 44)
                            .ymControlSurface(Circle(), onMedia: true, floating: true)
                    }
                    .buttonStyle(PressScale(scale: 0.92))
                    .accessibilityLabel(fav ? "取消收藏" : "收藏")
                }
            }
            .frame(maxWidth: 640, maxHeight: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, expanded ? 30 : 22)
        .padding(.vertical, expanded ? 24 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func page(_ s: HGSeries, rank: Int) -> some View {
        if landscape {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 14) {
                    NavigationLink(value: Route.series(s)) {
                        CoverView(url: s.cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.wide)
                            .dsPosterFrame(DS.Poster.Wide.standard)
                            .overlay { wobblyCover(s) }
                            .continuityZoomSource(s.id, in: ns)
                            .overlay(alignment: .bottomTrailing) { if let p = HomeFmt.progress(s) { HomeBadge(text: p).padding(5) } }
                            .accessibilityIdentifier("home.hero.cover")
                    }
                    .buttonStyle(PressScale(scale: 0.98))
                    VStack(alignment: .leading, spacing: 6) {
                        kickerRow(rank, size: 11)
                        Text(s.title).font(.stv(16, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let intro = introLine(s) {
                            Text(intro).font(.stv(12)).foregroundStyle(.white.opacity(0.74)).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // 时长/集数只在封面角标，meta 不再重复。
                Text(HomeFmt.cardMeta(s)).font(.stv(12)).foregroundStyle(.white.opacity(0.74)).lineLimit(1).padding(.top, 9)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    playButton(s)
                    detailButton(s)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
        } else {
            HStack(alignment: .top, spacing: 14) {
                NavigationLink(value: Route.series(s)) {
                    CoverView(url: s.cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.poster)
                        .dsPosterFrame(DS.Poster.standard)
                        .overlay {
                            LinearGradient(stops: [.init(color: .clear, location: 0.46), .init(color: .black.opacity(0.62), location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        }
                        .overlay { wobblyCover(s) }
                        .overlay(alignment: .bottomTrailing) {
                            if let e = DS.episodes(s) {
                                Text(e).font(.stv(11)).foregroundStyle(.white.opacity(0.9)).padding(.trailing, 8).padding(.bottom, 7)
                            }
                        }
                        .continuityZoomSource(s.id, in: ns)
                        .accessibilityIdentifier("home.hero.cover")
                }
                .buttonStyle(PressScale(scale: 0.98))
                info(s, rank: rank)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func info(_ s: HGSeries, rank: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            kickerRow(rank, size: 11)
            Text(s.title).font(.stv(20, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            // 集数只在封面角标；meta 给类型/热度，简介行给主演。
            Text(HomeFmt.cardMeta(s)).font(.stv(12)).foregroundStyle(.white.opacity(0.74)).lineLimit(1)
                .padding(.top, 7)
            if let intro = introLine(s) {
                Text(intro).font(.stv(12)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                    .padding(.top, 3)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                playButton(s)
                detailButton(s)
            }
        }
        .padding(.top, 3).padding(.bottom, 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var dots: some View {
        HStack(spacing: 4) {
            ForEach(picks.indices, id: \.self) { i in
                Capsule().fill(i == index ? STVTheme.accent : Color.white.opacity(0.38)).frame(width: i == index ? 16 : 5, height: 5)
            }
        }
        .animation(DS.motion(DS.select, reduce: reduceMotion), value: index)
        .padding(.trailing, isTablet ? 28 : 14).padding(.bottom, isTablet ? 18 : 14 + 1 + 13.5)
        .opacity(picks.count > 1 ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(index + 1) 部，共 \(picks.count) 部")
        .accessibilityIdentifier("home.hero.dots")
    }
}

/// ui-redesign 10 `.cw`: horizontal 继续观看 cards on phones; 横版标准宽网格 on tablets
/// (列数与横版网格一致) so the right edge stays 0px flush with the poster matrix below.
struct HomeContinueRow: View {
    @Environment(\.zoomNS) private var ns
    @Environment(\.layoutMetrics) private var layout
    let items: [WatchProgress]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HomeSectionHeader(title: "继续观看", inset: layout.pagePadding) {
                NavigationLink(value: Route.history) { MoreLabel() }.buttonStyle(.plain).accessibilityIdentifier("home.more.继续观看")
            }
            if layout.continueGridCols > 0 {
                let cols = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: layout.continueGridCols)
                LazyVGrid(columns: cols, spacing: 14) {
                    ForEach(Array(items.prefix(layout.continueGridCols))) { p in
                        tabletContinueCard(p)
                    }
                }
                .padding(.horizontal, layout.pagePadding)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(items) { p in
                            ZStack(alignment: .trailing) {
                                NavigationLink(value: Route.series(p.series)) { card(p) }
                                    .buttonStyle(PressScale(scale: 0.98))
                                    .contextMenu { Button("删除观看记录", systemImage: "trash", role: .destructive) { LibraryStore.shared.removeProgress(p.series) } }
                                NavigationLink(value: Route.play(p.series, p.episodeIndex)) { playButton }
                                    .buttonStyle(PressScale()).padding(.trailing, 12)
                                    .accessibilityLabel("继续播放 \(p.series.title)")
                            }
                        }
                    }
                    .padding(.horizontal, layout.pagePadding).padding(.vertical, 2)
                }
                .frame(height: 94)
                .compatScrollBounceBasedOnSize(axes: .horizontal)
            }
        }
    }

    private func tabletContinueCard(_ p: WatchProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                NavigationLink(value: Route.series(p.series)) {
                    Color.clear
                        .aspectRatio(DS.Poster.wideAspect, contentMode: .fit)
                        .overlay {
                            if p.series.cover.isEmpty {
                                ZStack {
                                    LinearGradient(
                                        colors: [Color(red: 0.14, green: 0.16, blue: 0.21), Color(red: 0.08, green: 0.09, blue: 0.12)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing
                                    )
                                    Image(systemName: "film")
                                        .font(.stv(24, weight: .light))
                                        .foregroundStyle(.white.opacity(0.30))
                                }
                            } else {
                                CoverView(url: p.series.cover, corner: 0, maxPixelSize: CoverPixels.wide)
                                    .continuityZoomSource(p.series.id, in: ns)
                            }
                        }
                        .overlay {
                            LinearGradient(
                                // 多停点缓入曲线：单段线性渐变在停点处斜率突变，
                                // 会在卡片下半截留一条横带硬边（马赫带），滚动时像遮罩在动。
                                stops: [
                                    .init(color: .black.opacity(0), location: 0.30),
                                    .init(color: .black.opacity(0.03), location: 0.50),
                                    .init(color: .black.opacity(0.10), location: 0.68),
                                    .init(color: .black.opacity(0.24), location: 0.84),
                                    .init(color: .black.opacity(0.44), location: 1),
                                ],
                                startPoint: .top, endPoint: .bottom
                            )
                        }
                        .overlay(alignment: .bottomLeading) {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Color.white.opacity(0.22)
                                    STVTheme.accent.frame(width: g.size.width * CGFloat(min(max(p.fraction, 0.04), 1)))
                                }
                            }
                            .frame(height: 3)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                }
                .buttonStyle(PressScale(scale: 0.98))
                .contextMenu { Button("删除观看记录", systemImage: "trash", role: .destructive) { LibraryStore.shared.removeProgress(p.series) } }

                NavigationLink(value: Route.play(p.series, p.episodeIndex)) {
                    Image(systemName: "play.fill")
                        .font(.stv(13, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: 1)
                        .frame(width: 36, height: 36)
                        .liquidGlass(Circle(), tone: .clear, interactive: true, onMedia: true)
                }
                .buttonStyle(PressScale(scale: 0.92))
                .padding(.trailing, 10)
                .padding(.bottom, 11)
                .accessibilityLabel("继续播放 \(p.series.title)")
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(p.series.title)
                    .font(.stv(14, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                Text(line(p))
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func card(_ p: WatchProgress) -> some View {
        HStack(spacing: 12) {
            CoverView(url: p.series.cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.thumb).dsPosterFrame(DS.Poster.thumb).continuityZoomSource(p.series.id, in: ns)
            VStack(alignment: .leading, spacing: 0) {
                Text(p.series.title).font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1)
                Text(line(p)).font(.stv(12)).foregroundStyle(STVTheme.secondary).lineLimit(1).padding(.top, 2)
                DSProgressBar(value: p.fraction).padding(.top, 9)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 38, height: 38)
        }
        .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 10)
        .frame(width: 296)
        .dsCard(DS.Radius.xl)
    }

    private var playButton: some View {
        Image(systemName: "play.fill").font(.stv(13, weight: .bold)).foregroundStyle(STVTheme.accent)
            .offset(x: 1)
            .frame(width: 38, height: 38)
            .background(Circle().fill(STVTheme.accentSoft))
            .overlay(Circle().strokeBorder(STVTheme.accentLine, lineWidth: 0.9))
            .contentShape(Circle())
    }

    private func line(_ p: WatchProgress) -> String {
        if p.series.source.isLongVideo { return Fmt.resume(p) }
        let total = p.series.episodeCount
        return total > 0 ? "看到第 \(p.episodeNumber) 集 · 共 \(total) 集" : "看到第 \(p.episodeNumber) 集"
    }
}

/// ui-redesign 10/11: horizontal row on phones; borderless 4/5/6-column poster matrix for the primary tablet board.
struct HomeShelf: View {
    @Environment(\.layoutMetrics) private var layout
    let title: String
    let note: String?
    let items: [HGSeries]
    var more: BoardSpec? = nil
    var gridOnTablet: Bool = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HomeSectionHeader(title: title, note: note, inset: layout.pagePadding) {
                if let more {
                    NavigationLink(value: Route.board(more)) { MoreLabel() }.buttonStyle(.plain).accessibilityIdentifier("home.more.\(title)")
                }
            }
            if !items.isEmpty {
                let landscape = items.first?.isLandscapeCover ?? false
                if gridOnTablet && layout.tier != .compact && !landscape {
                    LazyVGrid(columns: layout.posterGridItems(spacing: 12), spacing: 16) {
                        ForEach(items) { s in
                            PosterCellView(series: s, subtitle: HomeFmt.cardMeta(s))
                                .accessibilityIdentifier("home.card")
                        }
                    }
                    .padding(.horizontal, layout.pagePadding)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(items) { s in
                                PosterCellView(series: s, subtitle: HomeFmt.cardMeta(s))
                                    .frame(width: landscape ? layout.wideShelfCardWidth : layout.shelfCardWidth)
                                    .accessibilityIdentifier("home.card")
                            }
                        }
                        .padding(.horizontal, layout.pagePadding)
                    }
                    .compatScrollBounceBasedOnSize(axes: .horizontal)
                }
            }
        }
    }
}

struct HomeBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.stv(10, weight: .semibold)).foregroundStyle(.white).monospacedDigit()
            .lineLimit(1).padding(.horizontal, 5).frame(height: 17)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: DS.Radius.xs))
    }
}

/// Full list of one board, 3-column numbered grid with infinite paging.
struct BoardListView: View {
    let board: BoardSpec
    @StateObject private var pager = Pager()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let e = pager.error, pager.items.isEmpty { ErrorStateView(error: e) { reload() } }
                else {
                    NumberedGrid(items: pager.items, numbered: board.isRank, hasMore: pager.hasMore, loading: pager.isLoading) { pager.loadMore() }
                    if let e = pager.error { PagerErrorFooter(error: e) { pager.retry() } }
                }
            }.padding(.top, DS.Space.pageTop).padding(.bottom, DS.Space.pageBottom)
        }
        .accessibilityIdentifier("screen.board")
        .dsNavigation(board.title)
        .task { if pager.items.isEmpty { reload() } }
    }
    private func reload() { let b = board; pager.reset { try await b.fetch($0, $1) } }
}

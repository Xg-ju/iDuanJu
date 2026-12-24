import SwiftUI

/// 分页取数失败 / 整页重复时的可见错误（此前静默卡死：列表停在原地、无重试入口）。
struct PagerLoadError: LocalizedError {
    var errorDescription: String? { "加载更多失败，点重试继续" }
}

@MainActor
final class Pager: ObservableObject {
    /// Defensive ceiling so buggy plugins that keep returning `hasMore: true` cannot exhaust memory.
    private let maximumItems = 600
    /// 整页都是已见条目时自动续拉的上限，超过就显形报错而不是无限请求或静默停住。
    private let maximumDuplicatePages = 3
    @Published var items: [HGSeries] = []
    @Published var hasMore = true
    @Published var isLoading = false
    @Published var error: Error?
    @Published private(set) var page = HGPage(items: [], hasMore: true, nextOffset: 0)
    private var fetch: ((HGPage, [HGSeries]) async throws -> HGPage)?
    private var token = UUID()

    func reset(_ f: @escaping (HGPage, [HGSeries]) async throws -> HGPage) {
        fetch = f; items = []; hasMore = true; error = nil; isLoading = false
        page = HGPage(items: [], hasMore: true, nextOffset: 0); token = UUID()
        loadMore()
    }

    /// 失败后显式重试同一页（`page` 未推进）；普通 `loadMore()` 在有错误时不自动重发，
    /// 避免列表触发格反复出现时无提示地循环请求。
    func retry() {
        guard error != nil else { return }
        error = nil
        loadMore()
    }

    /// 下拉刷新等待首屏真正拉完（refreshable 据此收起菊花，不假装刷新完）。
    /// 上限约 30 秒：插件请求挂死时不把下拉刷新永久堵住。
    func waitUntilIdle() async {
        var waited = 0
        while isLoading, waited < 150 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }
    }

    func loadMore() {
        guard let fetch, hasMore, !isLoading, error == nil else { return }
        isLoading = true
        let t = token
        Task {
            var duplicatePages = 0
            while true {
                let prev = page, seen = items
                do {
                    let p = try await fetch(prev, seen)
                    guard t == token else { return }
                    var ids = Set(items.map(\.id))
                    let fresh = p.items.filter { ids.insert($0.id).inserted }
                    let room = max(0, maximumItems - items.count)
                    let added = Array(fresh.prefix(room))
                    items += added
                    // 新页封面预取进共享缓存（首页/找剧/搜索共用此 Pager）：
                    // 滚动到新页时图已在内存/磁盘，不现拉。竖版 poster 档、
                    // 横版 wide 档，与网格实际解码档位一致。
                    CoverStore.shared.prefetch(
                        urls: added.filter { !$0.isLandscapeCover }.map(\.cover),
                        maxPixelSize: CoverPixels.poster)
                    CoverStore.shared.prefetch(
                        urls: added.filter(\.isLandscapeCover).map(\.cover),
                        maxPixelSize: CoverPixels.wide)
                    page = p
                    hasMore = p.hasMore && !p.items.isEmpty && items.count < maximumItems
                    error = nil
                    // 整页重复且声称还有下一页：触发格不会再出现，必须自己续拉，
                    // 否则列表静默卡死。连续多页全重复则显形报错、保留重试入口。
                    if fresh.isEmpty, hasMore {
                        duplicatePages += 1
                        if duplicatePages <= maximumDuplicatePages { continue }
                        error = PagerLoadError()
                    }
                    break
                } catch {
                    guard t == token else { return }
                    // page 不推进、hasMore 保持原值，retry() 可原地续拉这一页。
                    self.error = error
                    break
                }
            }
            if t == token { isLoading = false }
        }
    }
}

/// 已有内容时分页失败的底部重试行（首屏失败仍走整页 `ErrorStateView`）。
struct PagerErrorFooter: View {
    let error: Error
    let retry: () -> Void
    var body: some View {
        HStack(spacing: DS.Space.s10) {
            Image(systemName: "wifi.exclamationmark").font(.stv(13, weight: .semibold))
            Text("加载更多失败：\(userMessage(error))").font(.stv(13)).lineLimit(2)
            Spacer(minLength: 0)
            Button { retry() } label: { MiniButtonLabel(title: "重试") }
                .buttonStyle(PressScale())
        }
        .foregroundStyle(STVTheme.secondary)
        .padding(.horizontal, DS.Space.page).padding(.vertical, 14)
        .accessibilityIdentifier("pager.errorFooter")
    }
}

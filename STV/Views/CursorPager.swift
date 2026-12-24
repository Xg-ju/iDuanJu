import Foundation

/// Cursor 分页状态机（收敛批6 状态系统）：各 cursor 分页共用一份语义，
/// 视图只负责取数与呈现 items。
///
/// 统一保证：
/// - 去重：整页/跨页按 id 去重，`apply` 只回新鲜 id，调用方按它取条目；
/// - 重复页自动续拉：整页都是已见条目且还有下一页时回 `.continueLoading`，
///   调用方立刻用新 cursor 再拉，上限 3 页；超限转分页失败（footer 重试，
///   cursor 保留，不静默卡死也不无限请求）；
/// - 分页失败保留 cursor 与 hasMore，footer 点重试原地续拉同一页；
/// - generation 防旧覆盖：reset/切频道/切账号推进代次，旧响应一律 `.stale`。
///
/// 页码型分页（漫画/书源 page=1,2…）不套这个：cursor 语义不同，保留各自
/// 实现并在报告里说明。片源 HGSeries 分页走既有 `Pager`（同一套语义）。
struct CursorPager {
    enum Outcome: Equatable {
        /// 旧代次响应，丢弃（什么都不改）。
        case stale
        /// 已应用；freshIDs 是本页新鲜条目 id（已去重、保序）。
        case applied(freshIDs: [String])
        /// 整页重复但还有下一页：用 `cursor` 立刻续拉（loading 态保持）。
        case continueLoading
        /// 连续重复页超限：已转分页失败，footer 重试保留 cursor。
        case duplicateLimit
    }

    /// 整页重复自动续拉上限。
    static let maximumDuplicatePages = 3

    private(set) var generation = 0
    private(set) var cursor = ""
    private(set) var hasMore = true
    private(set) var isLoadingFirst = false
    private(set) var isLoadingMore = false
    /// 分页失败文案（footer 重试用）；首屏失败由各页自己的错误态承担。
    private(set) var loadMoreFailure: String?

    private var seen: Set<String> = []
    private var duplicatePages = 0

    var isLoading: Bool { isLoadingFirst || isLoadingMore }

    /// 首屏/切频道/下拉刷新：推进代次，旧响应作废。
    @discardableResult
    mutating func reset() -> Int {
        generation += 1
        cursor = ""
        hasMore = true
        isLoadingFirst = true
        isLoadingMore = false
        loadMoreFailure = nil
        seen = []
        duplicatePages = 0
        return generation
    }

    /// 只作废在途请求（切频道恢复快照等），不进入加载态。
    mutating func invalidate() {
        generation += 1
        isLoadingFirst = false
        isLoadingMore = false
    }

    /// 从缓存/快照恢复分页位置（频道 tab 缓存、抖音频道快照）。
    mutating func restore(cursor: String, hasMore: Bool, seenIDs: [String]) {
        generation += 1
        self.cursor = cursor
        self.hasMore = hasMore && !cursor.isEmpty
        isLoadingFirst = false
        isLoadingMore = false
        loadMoreFailure = nil
        seen = Set(seenIDs)
        duplicatePages = 0
    }

    /// 把外部已展示条目登记进已见集（如 hero/货架扣掉的卡、prepend 的卡），
    /// 后续分页不再重复出现。
    mutating func noteSeen(_ ids: [String]) {
        seen.formUnion(ids)
    }

    /// 开始拉下一页；不可拉（到底/加载中/分页失败待重试）回 nil。
    mutating func beginLoadMore() -> (generation: Int, cursor: String)? {
        guard hasMore, !isLoading, loadMoreFailure == nil, !cursor.isEmpty else { return nil }
        isLoadingMore = true
        return (generation, cursor)
    }

    /// footer 重试：清失败态、重置重复页计数，cursor 原样续拉。
    mutating func beginRetryLoadMore() -> (generation: Int, cursor: String)? {
        guard hasMore, !isLoading, !cursor.isEmpty else { return nil }
        loadMoreFailure = nil
        duplicatePages = 0
        isLoadingMore = true
        return (generation, cursor)
    }

    /// 应用一页。`replacing` = 首屏（已见集先清空再登记本页）。
    /// `pageHasMore` 为 nil 时按 cursor 是否为空判断；cursor 为空一律到底
    /// （再拉只会拿空 cursor 重拉首屏）。
    mutating func apply(ids: [String], nextCursor: String?, pageHasMore: Bool?,
                        generation gen: Int, replacing: Bool) -> Outcome {
        guard gen == generation else { return .stale }
        if replacing { seen = [] }
        var fresh: [String] = []
        for id in ids where seen.insert(id).inserted {
            fresh.append(id)
        }
        cursor = nextCursor ?? ""
        hasMore = (pageHasMore ?? !cursor.isEmpty) && !cursor.isEmpty
        if fresh.isEmpty, hasMore {
            duplicatePages += 1
            if duplicatePages <= Self.maximumDuplicatePages {
                // 续拉期间保持 loading 态，触发格不重复进入。
                if replacing { isLoadingFirst = true } else { isLoadingMore = true }
                return .continueLoading
            }
            isLoadingFirst = false
            isLoadingMore = false
            loadMoreFailure = "加载更多失败"
            return .duplicateLimit
        }
        duplicatePages = 0
        isLoadingFirst = false
        isLoadingMore = false
        loadMoreFailure = nil
        return .applied(freshIDs: fresh)
    }

    /// 一页取数失败。分页失败保留 cursor/hasMore 供 footer 重试；
    /// 首屏失败只清加载态，错误呈现归调用方。旧代次回 false。
    @discardableResult
    mutating func fail(_ error: Error, generation gen: Int, replacing: Bool) -> Bool {
        guard gen == generation else { return false }
        isLoadingFirst = false
        isLoadingMore = false
        if !replacing {
            loadMoreFailure = userMessage(error)
        }
        return true
    }

    /// 首屏明确到底/无更多（如频道不支持分页）时收口。
    mutating func finish(hasMore: Bool = false) {
        self.hasMore = hasMore
        isLoadingFirst = false
        isLoadingMore = false
    }
}

/// 链式呈现（收敛批6）：先关当前 sheet、等它真正退场（onDismiss）再开下一个，
/// 替代三份各写一份的 `presentAfterDismiss` 定时器猜测。
/// 用法：回调里 `chain.schedule { next = ... }` 后照常关当前 sheet；
/// 每个可能被链式关闭的 sheet/fullScreenCover 挂 `onDismiss: { chain.runPending() }`。
/// 用户手动关 sheet 时没有待办动作，runPending 是空操作。
@MainActor
final class DismissChain {
    private var pending: (() -> Void)?

    func schedule(_ action: @escaping () -> Void) {
        pending = action
    }

    func runPending() {
        let action = pending
        pending = nil
        action?()
    }
}

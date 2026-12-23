import SwiftUI
import UIKit

/// 滚动位置记忆：换字体 / 换高亮色这类「整树重建」后，把页面滚回原来的位置，而不是弹回顶部。
///
/// 用法：挂在 ScrollView 内容上（`.background(ScrollOffsetKeeper(key: "profile"))`），
/// 它会沿响应链找到所在的 UIScrollView，持续记录偏移；视图被重建时新实例负责恢复。
struct ScrollOffsetKeeper: UIViewRepresentable {
    let key: String

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.key = key
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        if uiView.key != key { uiView.key = key }
    }

    final class ProbeView: UIView {
        var key: String = ""
        private weak var scrollView: UIScrollView?
        private var observation: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let sv = findScrollView() else { return }
            scrollView = sv
            observation = sv.observe(\.contentOffset, options: [.new]) { [weak self] view, _ in
                guard let key = self?.key, !key.isEmpty else { return }
                ScrollMemory.shared.set(view.contentOffset.y, for: key)
            }
            // 恢复放在下一帧：此时内容已经布局完，才夹得到正确的最大偏移。
            if let saved = ScrollMemory.shared.offset(for: key), saved > 1 {
                DispatchQueue.main.async { [weak sv] in
                    guard let sv, sv.contentSize.height > sv.bounds.height else { return }
                    let maxY = max(sv.contentSize.height - sv.bounds.height, 0)
                    sv.setContentOffset(CGPoint(x: 0, y: min(saved, maxY)), animated: false)
                }
            }
        }

        private func findScrollView() -> UIScrollView? {
            var view: UIView? = superview
            while let current = view {
                if let sv = current as? UIScrollView { return sv }
                view = current.superview
            }
            return nil
        }
    }
}

/// 跨视图重建保存滚动偏移（进程内，按 key 记账）。
final class ScrollMemory {
    static let shared = ScrollMemory()
    private var offsets: [String: CGFloat] = [:]

    func set(_ y: CGFloat, for key: String) {
        guard !key.isEmpty else { return }
        offsets[key] = y
    }

    func offset(for key: String) -> CGFloat? { offsets[key] }

    func clear(_ key: String) { offsets[key] = nil }
}

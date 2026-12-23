import SwiftUI

/// 两栏等宽布局：左右各固定拿到 (可用宽 - 间距) / 2。
///
/// 为什么不直接用 `HStack + frame(maxWidth: .infinity)`：
/// HStack 会先按子视图的 ideal 宽度分配，右栏一旦出现不可压缩的横向内容
/// （并排主题卡、分段控件、长副标题行），右栏 ideal 变宽后就会挤窄左栏，
/// 表现为「左右分栏一窄一宽、卡片贴到屏幕边」。这里把宽度写死成一分为二，
/// 布局不再受内容 ideal 宽度影响，也不用靠 padding/offset 去补。
struct EqualHSplit: Layout {
    var spacing: CGFloat = 20

    private func columnWidth(_ total: CGFloat) -> CGFloat {
        max(0, (total - spacing) / 2)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 0
        let col = columnWidth(total)
        var height: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: col, height: nil))
            height = max(height, size.height)
        }
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let col = columnWidth(bounds.width)
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (col + spacing)
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: col, height: nil)
            )
        }
    }
}

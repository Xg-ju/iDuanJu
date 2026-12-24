import SwiftUI

/// 流式 chip 排布：按 chip 自身宽度逐行填充、放不下换行。
/// 替代用 `GridItem(.adaptive)` 冒充流式排布的旧写法——固定列宽会在
/// chip 之间留大空隙，长词还会被列宽截断（历史搜索 / 热搜）。
/// 单个 chip 宽于容器时钳到容器宽，内部文字自行截断，不溢出。
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = DS.Space.sm
    var centered = false

    private func rows(_ subviews: Subviews, _ width: CGFloat) -> [[(Int, CGSize)]] {
        var rows: [[(Int, CGSize)]] = []
        var row: [(Int, CGSize)] = []
        var used: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let ideal = v.sizeThatFits(.unspecified)
            let size = CGSize(width: min(ideal.width, width), height: ideal.height)
            if !row.isEmpty && used + spacing + size.width > width {
                rows.append(row); row = []; used = 0
            }
            row.append((i, size))
            used += size.width + (row.count > 1 ? spacing : 0)
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let rows = rows(subviews, width)
        let height = rows.reduce(CGFloat.zero) { sum, row in
            sum + (row.map(\.1.height).max() ?? 0)
        } + CGFloat(max(0, rows.count - 1)) * spacing
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, bounds.width) {
            let rowWidth = row.reduce(CGFloat.zero) { $0 + $1.1.width }
                + CGFloat(max(0, row.count - 1)) * spacing
            var x = bounds.minX + (centered ? max(0, (bounds.width - rowWidth) / 2) : 0)
            let height = row.map(\.1.height).max() ?? 0
            for (i, size) in row {
                subviews[i].place(at: CGPoint(x: x, y: y),
                                  proposal: ProposedViewSize(width: size.width, height: size.height))
                x += size.width + spacing
            }
            y += height + spacing
        }
    }
}

/// 自适应胶囊（Level-3 chip 的图标/菜单变体）：选中语义与 ToneChip 统一——
/// accentSoft 浅底 + accent 字/图标 + accentLine 描边，不再 accent 实心 + 白字。
///
/// 高度档位统一走 `DS.Metric`：筛选 chip `chipHeight`(32)，菜单胶囊传
/// `menuHeight`(40)。用 `minHeight` 而非写死高度：自定义字号调大后胶囊
/// 随行高长高，不裁字、不撑破整行；`lineLimit(1)` + 横向 `fixedSize` 不压缩换行。
struct AdaptiveChip<Label: View>: View {
    var active = false
    var leadingSymbol: String? = nil
    var symbolSize: CGFloat = 15
    var horizontalPadding: CGFloat = 14
    var height: CGFloat = DS.Metric.chipHeight
    @ViewBuilder var label: () -> Label
    @Environment(\.appVisualTheme) private var visualTheme

    var body: some View {
        HStack(spacing: 6) {
            if let leadingSymbol {
                Image(systemName: leadingSymbol)
                    .font(.stv(symbolSize, weight: .semibold))
                    .foregroundStyle(active ? STVTheme.accent : STVTheme.textSecondary)
            }
            label()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 6)
        .frame(minHeight: height)
        .background(
            active ? AnyShapeStyle(STVTheme.accentSoft) : AnyShapeStyle(STVTheme.glass),
            in: Capsule()
        )
        // 手绘金未选中虚线描边、选中实线强调描边（与 ToneChip 同口径）；
        // 发现页平台胶囊由此在手绘金下带手绘描边。
        .overlay(Capsule().strokeBorder(active ? STVTheme.accentLine : STVTheme.glassBorder,
                                        style: DSHandDrawn.rimStyle(
                                            gold: visualTheme == .doodleGold && !active,
                                            lineWidth: active ? 1 : 0.7, dash: [4.5, 3.5])))
        .contentShape(Capsule())
    }
}

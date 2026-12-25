import SwiftUI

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
        .overlay(Capsule().stroke(active ? STVTheme.accentLine : STVTheme.glassBorder,
                                  lineWidth: active ? 1 : 0.7))
        .contentShape(Capsule())
    }
}

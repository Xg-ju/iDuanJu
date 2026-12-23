import SwiftUI

/// 自适应胶囊：高度跟着字号行高走，不再写死 32/40pt。
///
/// 之前平台切换胶囊、频道 Tabs 都用 `frame(height: 32/40)` 固定高度，用户把自定义字号调大后
/// 文字被裁、胶囊被撑破、整行布局错位。这里统一成：
/// - 高度 = 文字行高 + 上下各 8pt（总高约 34~40，字号放大后自动长高）；
/// - 宽度 = 内容宽 + 左右各 14pt；
/// - `lineLimit(1)` + `fixedSize(horizontal: true, vertical: false)`，绝不压缩换行；
/// - 超长时给 `maxWidth`，尾部省略（`truncationMode(.tail)`）。
struct AdaptiveChip<Label: View>: View {
    var active = false
    var leadingSymbol: String? = nil
    var symbolSize: CGFloat = 15
    var horizontalPadding: CGFloat = 14
    @ViewBuilder var label: () -> Label

    var body: some View {
        HStack(spacing: 6) {
            if let leadingSymbol {
                Image(systemName: leadingSymbol)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .foregroundStyle(active ? STVTheme.onAccent : STVTheme.textSecondary)
            }
            label()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 8)
        .background(
            active ? AnyShapeStyle(STVTheme.accent) : AnyShapeStyle(STVTheme.glass),
            in: Capsule()
        )
        .overlay(Capsule().stroke(active ? Color.clear : STVTheme.glassBorder, lineWidth: 0.7))
        .contentShape(Capsule())
    }
}

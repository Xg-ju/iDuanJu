import SwiftUI
import UIKit

/// 自绘取色弹窗：网格色块 + 光谱圆盘 + 亮度滑块 + Hex 输入。
/// 点「完成」一定落盘成色块并立即设为当前高亮（不再出现「选了色但没保存」）。
struct AccentPickerSheet: View {
    /// 传 nil = 新增；传旧 hex = 长按编辑该色块。
    var editingHex: String? = nil

    @ObservedObject private var accent = AppAccentStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var hue: Double = 0.24
    @State private var saturation: Double = 0.92
    @State private var brightness: Double = 0.72
    @State private var hexText: String = ""
    @State private var errorText: String?
    @State private var didLoad = false

    private var currentColor: Color {
        Color(hue: hue, saturation: saturation, brightness: brightness)
    }

    private var currentHex: String {
        AppAccentStore.normalizedHex(hexText) ?? AppAccentStore.hex(UIColor(currentColor)) ?? "#C8F542"
    }

    var body: some View {
        AppModalContainer(
            title: editingHex == nil ? "添加颜色" : "编辑颜色",
            onCancel: { dismiss() },
            onConfirm: { commit() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                preview
                wheel
                systemPickerRow
                brightnessSlider
                hexField
                swatchGrid
                if let errorText {
                    Text(errorText)
                        .dsFont(12, relativeTo: .caption, role: .body)
                        .foregroundStyle(STVTheme.danger)
                        .padding(.horizontal, DS.Space.xxs)
                }
                Text("最多 \(AppAccentStore.maxCustomColors) 个自定义色，合计 \(AppAccentStore.maxDots) 个色点。长按色点可以编辑或删除。")
                    .dsFont(11, relativeTo: .caption2, role: .body)
                    .foregroundStyle(STVTheme.textTertiary)
            }
            .padding(16)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .onAppear(perform: load)
    }

    // MARK: 预览

    private var preview: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(currentColor)
                Circle().strokeBorder(AppAccentStore.onColor(forHexValue: currentHex, dark: false).opacity(0.35), lineWidth: 1)
                Image(systemName: "checkmark")
                    .font(.stv(16, weight: .heavy))
                    .foregroundStyle(AppAccentStore.onColor(forHexValue: currentHex, dark: false))
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(currentHex)
                    .font(.stv(16, weight: .semibold, design: .monospaced))
                    .foregroundStyle(STVTheme.textPrimary)
                Text("这一颜色会立即应用到全站高亮")
                    .dsFont(11, relativeTo: .caption2, role: .body)
                    .foregroundStyle(STVTheme.textTertiary)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 光谱圆盘

    private var wheel: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            ZStack {
                Circle()
                    .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                    .overlay {
                        Circle().fill(
                            RadialGradient(colors: [Color(white: 1), Color(white: 1).opacity(0)], center: .center,
                                           startRadius: 0, endRadius: radius)
                        )
                    }
                    .overlay {
                        Circle().fill(Color.black.opacity(1 - brightness))
                    }
                    .frame(width: size, height: size)
                Circle()
                    .strokeBorder(Color.white, lineWidth: 2)
                    .frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.35), radius: 3)
                    .offset(x: markerOffset(radius: radius).width, y: markerOffset(radius: radius).height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // 圆盘在 GeometryReader 里居中，触点必须先减圆心，
                        // 否则画布比圆盘宽时取色整体偏移（旧实现直接拿 location 当相对坐标）。
                        pick(at: CGPoint(x: value.location.x - geo.size.width / 2,
                                         y: value.location.y - geo.size.height / 2),
                             radius: radius)
                    }
            )
        }
        .frame(height: 200)
        .accessibilityLabel("光谱取色")
    }

    private func markerOffset(radius: CGFloat) -> CGSize {
        let angle = hue * 2 * Double.pi
        let r = Double(radius) * 0.88 * saturation
        return CGSize(width: CGFloat(cos(angle) * r), height: CGFloat(sin(angle) * r))
    }

    /// point 为相对圆心的偏移。
    private func pick(at point: CGPoint, radius: CGFloat) {
        let dx = Double(point.x)
        let dy = Double(point.y)
        let distance = (dx * dx + dy * dy).squareRoot()
        var angle = atan2(dy, dx) / (2 * Double.pi)
        if angle < 0 { angle += 1 }
        hue = angle
        saturation = min(max(distance / (Double(radius) * 0.88), 0), 1)
        syncHexFromHSB()
    }

    // MARK: 系统取色

    /// 圆盘下方增加系统取色入口：色轮/滑杆/取色器都可精细选，选完同步回圆盘与 Hex。
    private var systemPickerRow: some View {
        HStack(spacing: 10) {
            ColorPicker(selection: Binding(
                get: { currentColor },
                set: { color in
                    if let hex = AppAccentStore.hex(UIColor(color)) {
                        applyHex(hex, updateField: true)
                    }
                }
            ), supportsOpacity: false) {
                Text("自定义取色")
                    .dsFont(14, .medium, role: .body)
                    .foregroundStyle(STVTheme.text)
            }
            .accessibilityIdentifier("accent.picker.system")
            Spacer(minLength: 0)
            Text("系统色轮精细选色")
                .dsFont(11, relativeTo: .caption2, role: .body)
                .foregroundStyle(STVTheme.textTertiary)
        }
        .padding(.horizontal, DS.Space.md)
        .frame(height: 46)
        .background(STVTheme.glassBackground, in: Capsule())
        .overlay(Capsule().stroke(STVTheme.cardBorder, lineWidth: 0.7))
    }

    // MARK: 亮度

    private var brightnessSlider: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.min")
                .font(.stv(12, weight: .semibold))
                .foregroundStyle(STVTheme.textTertiary)
            Slider(value: Binding(get: { brightness },
                                  set: { value in
                                      brightness = value
                                      syncHexFromHSB()
                                  }), in: 0.05...1)
                .tint(currentColor)
                .accessibilityLabel("亮度")
            Image(systemName: "sun.max")
                .font(.stv(12, weight: .semibold))
                .foregroundStyle(STVTheme.textTertiary)
        }
    }

    // MARK: Hex

    private var hexField: some View {
        HStack(spacing: 8) {
            TextField("#C8F542", text: $hexText)
                .font(.stv(15, weight: .medium, design: .monospaced))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(.horizontal, DS.Space.md)
                .frame(height: 44)
                .background(STVTheme.glassBackground, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .onChange(of: hexText) { value in
                    errorText = nil
                    guard let normalized = AppAccentStore.normalizedHex(value) else { return }
                    applyHex(normalized, updateField: false)
                }
            Button {
                guard let normalized = AppAccentStore.normalizedHex(hexText) else {
                    errorText = "Hex 不合法，用 #RRGGBB 或 3 位缩写"
                    return
                }
                applyHex(normalized, updateField: true)
            } label: {
                Text("应用")
                    .dsFont(13, .semibold, role: .button)
                    .foregroundStyle(STVTheme.accentOnPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(STVTheme.accentPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: 网格

    private static let grid: [String] = [
        "#C8F542", "#7ED957", "#2ED573", "#1EB980", "#0FBFCF", "#2D9CFF", "#5B6BFF", "#8E5BFF",
        "#C04BFF", "#FF4FA3", "#FF5C5C", "#FF7A1A", "#FFB020", "#FFD84D", "#F2F2F2", "#B9BEC7",
    ]

    private var swatchGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 8), spacing: 10) {
            ForEach(Self.grid, id: \.self) { hex in
                Button {
                    applyHex(hex, updateField: true)
                } label: {
                    Circle()
                        .fill(AppAccentStore.fill(forHex: hex))
                        .frame(width: 28, height: 28)
                        .overlay {
                            if currentHex.uppercased() == hex.uppercased() {
                                Circle().strokeBorder(STVTheme.textPrimary, lineWidth: 1.6).padding(-2)
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hex)
            }
        }
    }

    // MARK: 动作

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        let start = editingHex ?? accent.customHex ?? "#C8F542"
        applyHex(start, updateField: true)
    }

    private func applyHex(_ hex: String, updateField: Bool) {
        guard let color = AppAccentStore.color(fromHex: hex) else { return }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if color.getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
            hue = Double(h)
            saturation = Double(s)
            brightness = Double(max(b, 0.05))
        }
        if updateField { hexText = hex.hasPrefix("#") ? hex : "#" + hex }
    }

    private func syncHexFromHSB() {
        if let hex = AppAccentStore.hex(UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)) {
            hexText = hex
        }
    }

    private func commit() {
        let hex = currentHex
        guard AppAccentStore.color(fromHex: hex) != nil else {
            errorText = "Hex 不合法，用 #RRGGBB 或 3 位缩写"
            return
        }
        let result: AppAccentStore.AddResult
        if let editingHex {
            result = accent.replaceCustom(editingHex, withHex: hex)
        } else {
            result = accent.addCustom(hex: hex)
        }
        switch result {
        case .added, .selectedExisting:
            dismiss()
        case .limit:
            errorText = "最多添加 \(AppAccentStore.maxCustomColors) 个自定义颜色，长按色点可删除"
        case .invalid:
            errorText = "Hex 不合法，用 #RRGGBB 或 3 位缩写"
        }
    }
}

extension AppAccentStore {
    /// 色块上的对勾 / 描边颜色：按底色亮度选黑或白。
    static func onColor(forHexValue hex: String, dark: Bool) -> Color {
        guard let base = color(fromHex: hex) else { return .white }
        guard let on = onColor(for: (light: base, dark: base)) else { return .white }
        return Color(on)
    }
}

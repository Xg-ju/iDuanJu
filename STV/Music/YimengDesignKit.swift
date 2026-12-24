import SwiftUI
import UIKit

// MARK: - Yimeng Original Design System Tokens (1:1 with yimeng/ios/Yimeng/Theme.swift & Doodle.swift)

enum YMTheme {
    /// 高亮色统一走全局强调色（默认晴空青）。
    static var lime: Color { STVTheme.accentPrimary }
    static var limeLight: Color { STVTheme.accentPrimary }
    static let heart = Color(red: 1.0, green: 0.373, blue: 0.659)        // #FF5FA8
    static let gold = Color(red: 0.949, green: 0.718, blue: 0.020)       // #F2B705
    static let silver = Color(red: 0.604, green: 0.643, blue: 0.698)     // #9AA4B2
    static let bronze = Color(red: 0.780, green: 0.467, blue: 0.227)     // #C7773A
    static let paper = Color(red: 0.969, green: 0.945, blue: 0.902)      // #F7F1E6
    static let paperInk = Color(white: 0.10)

    static func accent(_ s: ColorScheme) -> Color { _ = s; return STVTheme.accentPrimary }
    static func base(_ s: ColorScheme) -> Color {
        s == .dark
            ? Color(red: 0.039, green: 0.039, blue: 0.047)
            : Color(red: 0.965, green: 0.961, blue: 0.945)
    }
    static func fg(_ s: ColorScheme) -> Color { STVTheme.text }
    static func secondary(_ s: ColorScheme) -> Color { STVTheme.secondary }
    static func fill(_ s: ColorScheme) -> Color { s == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06) }
    static func divider(_ s: ColorScheme) -> Color { s == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.08) }
}


// MARK: - Hand-Drawn Procedural Shapes（收敛批4.5 手绘预算恢复）
//
// 批3「装饰清零」删掉的手绘形状按预算取回：星星 / 蜡笔波浪 / 涂鸦下划线 /
// 涂鸦圈。预算（见 DesignKit DSHandDrawn）：默认主题只在页面大标题、选中态
// tab 下划线、空状态点睛，一屏最多两处；分区标题 / 设置行 / 侧栏未选中 /
// 卡片上不出现。手绘金主题在此基础上全站虚线描边连贯切换。
// 不恢复：YMWobblyFrame / YMCrownScribble（卡片与海报角标装饰，预算外）、
// YMAnimatedWave（持续动画无必要，大标题用静态双描波浪）。

/// Deterministic PRNG (SplitMix64)，涂鸦圈的可复现抖动种子。
struct YMSeededRNG {
    private var state: UInt64
    init(_ seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func range(_ lo: Double, _ hi: Double) -> Double {
        lo + (hi - lo) * (Double(next() >> 11) / Double(1 << 53))
    }
}

/// 四角星（大标题 / 空状态点睛）。
struct YMDoodleSparkle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let cx = r.midX, cy = r.midY
        let rx = r.width * 0.48, ry = r.height * 0.48
        p.move(to: CGPoint(x: cx, y: cy - ry))
        p.addQuadCurve(to: CGPoint(x: cx + rx, y: cy), control: CGPoint(x: cx + rx * 0.14, y: cy - ry * 0.14))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy + ry), control: CGPoint(x: cx + rx * 0.14, y: cy + ry * 0.14))
        p.addQuadCurve(to: CGPoint(x: cx - rx, y: cy), control: CGPoint(x: cx - rx * 0.14, y: cy + ry * 0.14))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy - ry), control: CGPoint(x: cx - rx * 0.14, y: cy - ry * 0.14))
        p.closeSubpath()
        return p
    }
}

/// 蜡笔波浪线（选中态 tab 下划线 / 大标题下波浪）。phase 供动画插值，
/// 静态使用恒 0。
struct YMCrayonWave: Shape {
    var waves: Int = 4
    var phase: CGFloat = 0
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let count = max(24, waves * 14)
        for i in 0...count {
            let t = CGFloat(i) / CGFloat(count)
            let x = r.minX + t * r.width
            let y = r.midY + sin(t * .pi * 2 * CGFloat(waves) - phase) * (r.height * 0.36)
            if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
        }
        return p
    }
}

/// 涂鸦下划线（单段弧线；大标题波浪的轻量变体，保留供点睛位选用）。
struct YMScribbleUnderline: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 2, y: r.midY + 1.5))
        p.addQuadCurve(to: CGPoint(x: r.maxX - 2, y: r.midY - 0.8), control: CGPoint(x: r.midX, y: r.minY + 1))
        return p
    }
}

/// 涂鸦圈（空状态图标盘外圈，一屏一处）。
struct YMScribbleCircle: Shape {
    var seed: UInt64 = 19
    func path(in r: CGRect) -> Path {
        var rng = YMSeededRNG(seed)
        let cx = r.midX, cy = r.midY
        let rx = r.width * 0.48, ry = r.height * 0.45
        var p = Path()
        let steps = 42
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let a = t * 2 * .pi * 1.08 - 0.35
            let wob = 1.0 + 0.05 * sin(a * 3) + rng.range(-0.025, 0.025)
            let pt = CGPoint(x: cx + CGFloat(cos(a) * wob) * rx, y: cy + CGFloat(sin(a) * wob) * ry)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}



/// Unified Yimeng hand-drawn double-pass crayon tab glyphs (1:1 with YMIcons.swift).
enum YMTabGlyph: Int {
    case home = 0
    case discover = 1
    case music = 2
    case profile = 3
    case search = 4

    func path(in size: CGFloat) -> Path {
        let unit: Path
        switch self {
        case .home:
            var p = Path()
            p.move(to: CGPoint(x: 0.50, y: 0.14))
            p.addLine(to: CGPoint(x: 0.88, y: 0.46))
            p.addLine(to: CGPoint(x: 0.78, y: 0.46))
            p.addLine(to: CGPoint(x: 0.78, y: 0.86))
            p.addLine(to: CGPoint(x: 0.56, y: 0.86))
            p.addLine(to: CGPoint(x: 0.56, y: 0.62))
            p.addLine(to: CGPoint(x: 0.44, y: 0.62))
            p.addLine(to: CGPoint(x: 0.44, y: 0.86))
            p.addLine(to: CGPoint(x: 0.22, y: 0.86))
            p.addLine(to: CGPoint(x: 0.22, y: 0.46))
            p.addLine(to: CGPoint(x: 0.12, y: 0.46))
            p.closeSubpath()
            unit = p
        case .discover:
            var p = Path()
            let r: CGFloat = 0.08
            p.addRoundedRect(in: CGRect(x: 0.16, y: 0.16, width: 0.28, height: 0.28), cornerSize: CGSize(width: r, height: r))
            p.addRoundedRect(in: CGRect(x: 0.56, y: 0.16, width: 0.28, height: 0.28), cornerSize: CGSize(width: r, height: r))
            p.addRoundedRect(in: CGRect(x: 0.16, y: 0.56, width: 0.28, height: 0.28), cornerSize: CGSize(width: r, height: r))
            p.addRoundedRect(in: CGRect(x: 0.56, y: 0.56, width: 0.28, height: 0.28), cornerSize: CGSize(width: r, height: r))
            unit = p
        case .music:
            var p = Path()
            p.addEllipse(in: CGRect(x: 0.17, y: 0.63, width: 0.22, height: 0.18))
            p.addEllipse(in: CGRect(x: 0.55, y: 0.56, width: 0.22, height: 0.18))
            p.move(to: CGPoint(x: 0.38, y: 0.71)); p.addLine(to: CGPoint(x: 0.38, y: 0.22))
            p.addLine(to: CGPoint(x: 0.76, y: 0.16)); p.addLine(to: CGPoint(x: 0.76, y: 0.64))
            unit = p
        case .profile:
            var p = Path()
            p.addEllipse(in: CGRect(x: 0.32, y: 0.13, width: 0.36, height: 0.36))
            p.move(to: CGPoint(x: 0.16, y: 0.87))
            p.addQuadCurve(to: CGPoint(x: 0.84, y: 0.87), control: CGPoint(x: 0.50, y: 0.49))
            unit = p
        case .search:
            var p = Path()
            p.addEllipse(in: CGRect(x: 0.18, y: 0.14, width: 0.52, height: 0.52))
            p.move(to: CGPoint(x: 0.62, y: 0.58)); p.addLine(to: CGPoint(x: 0.86, y: 0.84))
            unit = p
        }
        return unit.applying(CGAffineTransform(scaleX: size, y: size))
    }
}

/// Tab glyph icon, single stroke（双描涂鸦已清零，收敛批3）, draw-in when activated.
struct YMTabIcon: View {
    let glyph: YMTabGlyph
    var size: CGFloat = 21
    var active: Bool = false
    @Environment(\.colorScheme) private var scheme
    @State private var drawn: CGFloat = 1

    var body: some View {
        let ink = active ? YMTheme.accent(scheme) : YMTheme.fg(scheme).opacity(0.68)
        let path = glyph.path(in: size)
        let lw: CGFloat = active ? 1.85 : 1.55
        path
            .trim(from: 0, to: drawn)
            .stroke(ink, style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        .frame(width: size, height: size)
        .scaleEffect(active ? 1.04 : 1.0)
        .animation(.spring(response: 0.30, dampingFraction: 0.68), value: active)
        .compatOnChange(of: active) { isOn in
            guard isOn else { drawn = 1; return }
            drawn = 0.08
            withAnimation(.easeOut(duration: 0.38)) { drawn = 1 }
        }
    }
}

/// Frosted obsidian / warm-paper dock backdrop (used in `.doodle` mode).
/// Never wraps `Color.clear.glassEffect(...)` inside `.background` (which breaks iOS 26/27 lensing & foreground compositing).
struct YMDockSurface<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appVisualTheme) private var visualTheme

    var body: some View {
        // 手绘金：暖金底 + 金色虚线描边，与卡片/胶囊同一手绘语言；
        // 默认档保持曜石灰/暖纸实线（批4.5 前 dock 在手绘金下仍是素面灰）。
        let gold = visualTheme == .doodleGold
        ZStack {
            if !reduceTransparency {
                shape.fill(.ultraThinMaterial)
                    .environment(\.colorScheme, scheme)
            }
            shape.fill(
                gold
                    ? STVTheme.bar
                    : (scheme == .dark
                        ? Color(red: 0.055, green: 0.055, blue: 0.068).opacity(reduceTransparency ? 0.94 : 0.74)
                        : Color(red: 0.985, green: 0.980, blue: 0.968).opacity(reduceTransparency ? 0.96 : 0.84))
            )
            shape.strokeBorder(
                gold ? STVTheme.cardBorder
                     : (scheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.09)),
                style: DSHandDrawn.rimStyle(gold: gold, lineWidth: 0.8)
            )
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.10), radius: 14, y: 6)
        .allowsHitTesting(false)
    }
}

/// Applies floating dock chrome directly onto the content view:
/// - `.liquidGlass`: native iOS 26+ `.glassEffect` applied DIRECTLY to `content` so foreground icons/labels remain crystal-clear inside the glass lens.
/// - `.doodle`: crisp obsidian / warm-paper frosted `YMDockSurface` behind `content`.
private struct YMDockSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.appVisualTheme) private var visualTheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if visualTheme == .liquidGlass {
            content.liquidGlass(shape, tone: .regular, interactive: interactive)
        } else {
            content.background(YMDockSurface(shape: shape))
        }
    }
}

/// Frosted obsidian/paper control backdrop for search pills, nav circles, toolbar capsules and heart buttons (`.doodle` mode).
struct YMControlSurface<S: InsettableShape>: View {
    let shape: S
    var onMedia: Bool = false
    var floating: Bool = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.stvCardOpacity) private var cardOpacity
    @Environment(\.appVisualTheme) private var visualTheme

    private var isDark: Bool { onMedia || scheme == .dark }
    /// 手绘金描边只切非媒体面：压在视频/海报上的控件保持白描边，
    /// 不随主题变金（媒体 chrome 与页面主题解耦）。
    private var gold: Bool { visualTheme == .doodleGold && !onMedia }

    var body: some View {
        ZStack {
            if onMedia {
                if !reduceTransparency {
                    shape.fill(.ultraThinMaterial)
                        .environment(\.colorScheme, .dark)
                }
                shape.fill(Color(red: 0.045, green: 0.045, blue: 0.058).opacity(reduceTransparency ? 0.84 : 0.44))
            } else if floating {
                if !reduceTransparency {
                    shape.fill(.ultraThinMaterial)
                        .environment(\.colorScheme, isDark ? .dark : .light)
                }
                shape.fill(
                    gold
                        ? STVTheme.bar
                        : (isDark
                            ? Color(red: 0.072, green: 0.072, blue: 0.088).opacity(reduceTransparency ? 0.94 : 0.80)
                            : Color(red: 0.996, green: 0.993, blue: 0.986).opacity(reduceTransparency ? 0.96 : 0.86))
                )
            } else {
                shape.fill(STVTheme.card(opacity: cardOpacity))
            }
            let rimColor = onMedia
                ? Color.white.opacity(0.22)
                : gold
                    ? STVTheme.cardBorder
                    : (isDark ? Color.white.opacity(floating ? 0.13 : 0.14) : Color.black.opacity(floating ? 0.09 : 0.10))
            shape.strokeBorder(rimColor, style: DSHandDrawn.rimStyle(gold: gold, lineWidth: 0.8))
        }
        .shadow(
            color: onMedia
                ? Color.black.opacity(0.20)
                : (floating ? Color.black.opacity(isDark ? 0.26 : 0.06) : STVTheme.shadowSoft),
            radius: onMedia ? 7 : (floating ? 8 : 5),
            y: onMedia ? 3 : (floating ? 3 : 2)
        )
        .allowsHitTesting(false)
    }
}

/// Applies control surface chrome directly onto the content view:
/// - `.liquidGlass` (when `floating`): native iOS 26+ interactive `.glassEffect` applied DIRECTLY to `content`.
/// - `.doodle` or inline (`!floating`): `YMControlSurface` behind `content`.
private struct YMControlSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let onMedia: Bool
    let floating: Bool
    @Environment(\.appVisualTheme) private var visualTheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if visualTheme == .liquidGlass && floating {
            content.liquidGlass(shape, tone: onMedia ? .clear : .regular, interactive: true, onMedia: onMedia)
        } else {
            content.background(YMControlSurface(shape: shape, onMedia: onMedia, floating: floating))
        }
    }
}

extension View {
    func ymDockSurface<S: InsettableShape>(_ shape: S, interactive: Bool = true) -> some View {
        modifier(YMDockSurfaceModifier(shape: shape, interactive: interactive))
    }

    func ymControlSurface<S: InsettableShape>(_ shape: S, onMedia: Bool = false, floating: Bool = true) -> some View {
        modifier(YMControlSurfaceModifier(shape: shape, onMedia: onMedia, floating: floating))
    }
}


/// Physical perforated ticket stub (`今日乐签`) with semicircular top/bottom punch notches at `notchX`.
struct YMTicketShape: Shape {
    var cornerRadius: CGFloat = 16
    var notchX: CGFloat = 84
    var notchRadius: CGFloat = 7
    func path(in r: CGRect) -> Path {
        var p = Path()
        let cr = min(cornerRadius, min(r.width, r.height) / 2)
        let nx = min(max(notchX, cr + notchRadius + 4), r.width - cr - notchRadius - 4)
        p.move(to: CGPoint(x: r.minX + cr, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + nx - notchRadius, y: r.minY))
        p.addArc(center: CGPoint(x: r.minX + nx, y: r.minY), radius: notchRadius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        p.addLine(to: CGPoint(x: r.maxX - cr, y: r.minY))
        p.addArc(center: CGPoint(x: r.maxX - cr, y: r.minY + cr), radius: cr, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cr))
        p.addArc(center: CGPoint(x: r.maxX - cr, y: r.maxY - cr), radius: cr, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: r.minX + nx + notchRadius, y: r.maxY))
        p.addArc(center: CGPoint(x: r.minX + nx, y: r.maxY), radius: notchRadius, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: true)
        p.addLine(to: CGPoint(x: r.minX + cr, y: r.maxY))
        p.addArc(center: CGPoint(x: r.minX + cr, y: r.maxY - cr), radius: cr, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + cr))
        p.addArc(center: CGPoint(x: r.minX + cr, y: r.minY + cr), radius: cr, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

// MARK: - Yimeng Components (ChartCollage, YMToggle)



/// Music toggle: accent capsule when on（手绘金关态虚线描边，与 DSSwitch 同口径）。
struct YMToggleStyle: ToggleStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appVisualTheme) private var visualTheme
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 10)
            Button {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.78)) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? YMTheme.accent(scheme) : YMTheme.fill(scheme))
                        .overlay(
                            Capsule().strokeBorder(
                                configuration.isOn ? Color.clear : YMTheme.fg(scheme).opacity(0.24),
                                style: DSHandDrawn.rimStyle(gold: visualTheme == .doodleGold && !configuration.isOn,
                                                            lineWidth: 0.8, dash: [4.5, 3.5])
                            )
                        )
                    Circle()
                        .fill(Color.white)
                        .frame(width: 22, height: 22)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .padding(3)
                }
                .frame(width: 50, height: 28)
            }
            .buttonStyle(.plain)
        }
    }
}


/// Three fanned Polaroid covers for chart rows (`ChartCollage`).
struct YMChartCollage: View {
    let urls: [String]
    var body: some View {
        let picks = Array(urls.prefix(3))
        ZStack {
            if picks.count >= 3 {
                coverTile(picks[2]).rotationEffect(.degrees(-8)).offset(x: -2, y: 12)
            }
            if picks.count >= 2 {
                coverTile(picks[1]).rotationEffect(.degrees(7)).offset(x: 12, y: 0)
            }
            coverTile(picks.first ?? "").offset(x: -8, y: -8)
        }
        .dsPosterFrame(DS.Poster.Square.card)
    }

    private func coverTile(_ url: String) -> some View {
        YMCoverImage(url: url, corner: DS.Radius.sm)
            .dsPosterFrame(DS.Poster.Square.audioRow)
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous).stroke(Color.white.opacity(0.85), lineWidth: 1.8))
            .shadow(color: .black.opacity(0.26), radius: 5, y: 2)
    }
}

/// Lime-outlined `试听` capsule & subtle lossless `QualityBadge`.
struct YMPreviewCapsule: View {
    @Environment(\.colorScheme) private var scheme
    var label: String = "试听"
    var body: some View {
        Text(label)
            .font(.stv(10, weight: .semibold))
            .foregroundStyle(YMTheme.accent(scheme))
            .padding(.horizontal, 6)
            .frame(height: 17)
            .overlay(Capsule().stroke(YMTheme.accent(scheme), lineWidth: 1))
    }
}

struct YMQualityBadge: View {
    let label: String
    let lossless: Bool
    var body: some View {
        HStack(spacing: 5) {
            if lossless {
                Circle().fill(YMTheme.lime).frame(width: 5.5, height: 5.5)
            }
            Text(label)
                .font(.stv(11, weight: .semibold, design: .rounded))
                .tracking(0.4)
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 10)
        .frame(height: 23)
        .background(Capsule().fill(Color.white.opacity(0.10)))
        .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 0.9))
    }
}

/// 音乐封面：全站共享 CoverStore（内存+磁盘+降采样+请求合并），传输走
/// 直连去代理（direct，音乐 CDN 硬要求）；确定性渐变兜底。不再有音乐
/// 独立 NSCache——同一张图在音乐/首页/锁屏只缓存一份。
struct YMCoverImage: View {
    let url: String
    var corner: CGFloat = 12
    var isCircle: Bool = false

    @State private var loaded: UIImage?
    @State private var loadedURL: String?
    @State private var measuredPx: Int?
    @Environment(\.displayScale) private var scale

    /// 全站 CoverURL 归一化（//、&amp;、空格/中文等）；无效则空串走渐变占位。
    private var normalizedURL: String { CoverURL.normalize(url) ?? "" }

    var body: some View {
        let px = measuredPx ?? CoverPixels.poster
        let key = normalizedURL
        // 同 url 升档时保留旧图防闪烁；url 已变则旧图是别人的封面，不显示。
        let img = (loadedURL == key ? loaded : nil)
            ?? CoverStore.shared.cachedImage(url: key, maxPixelSize: px)
            ?? CoverStore.shared.cachedVariant(url: key)
        Group {
            if let img {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .clipped()
        .modifier(YMClipShapeModifier(corner: corner, isCircle: isCircle))
        .compatOnSize { size in
            let b = CoverPixels.bucket(max(size.width, size.height) * scale)
            // 只升档：转场缩小不触发重新解码。
            if b > (measuredPx ?? 0) { measuredPx = b }
        }
        .task(id: "\(key)|\(px)") {
            guard !key.isEmpty else { return }
            if let hit = CoverStore.shared.cachedImage(url: key, maxPixelSize: px) {
                loaded = hit
                loadedURL = key
                return
            }
            // 有限次退避重试（共 3 轮，0.6s/1.8s）；失败保留渐变+音符占位，不空白。
            for round in 0..<3 {
                if round > 0 {
                    do { try await Task.sleep(nanoseconds: round == 1 ? 600_000_000 : 1_800_000_000) }
                    catch { return }
                }
                do {
                    let fetched = try await CoverStore.shared.image(
                        url: key, headers: ["User-Agent": "Mozilla/5.0"],
                        maxPixelSize: px, direct: true)
                    guard !Task.isCancelled else { return }
                    loaded = fetched
                    loadedURL = key
                    return
                } catch {
                    if Task.isCancelled || !CoverURL.isRetryable(error) { return }
                }
            }
        }
    }

    private var placeholder: some View {
        let hue = Double(abs(url.hashValue) % 360) / 360.0
        return LinearGradient(
            colors: [Color(hue: hue, saturation: 0.45, brightness: 0.28), Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.35, brightness: 0.14)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            Image(systemName: "music.note")
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.35))
        }
    }
}

private struct YMClipShapeModifier: ViewModifier {
    let corner: CGFloat
    let isCircle: Bool
    func body(content: Content) -> some View {
        if isCircle { content.clipShape(Circle()) }
        else { content.clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous)) }
    }
}

import SwiftUI
import UIKit

// 发现页 1.0.84 移植垫片：只补 1.0.59 共用层缺失的发现页依赖，
// 不整文件覆盖 DesignKit/DSOverlays/CoverImage，避免带回全站外观改动。

extension DS.Space {
    static var s10: CGFloat { 10 }
    static var s14: CGFloat { 14 }
    static var pageTop: CGFloat { 8 }
    static var pageBottom: CGFloat { 24 }
    static var pageLeading: CGFloat { page }
    static var pageTrailing: CGFloat { page }
}

extension DS {
    enum Poster {
        static var aspect: CGFloat { 3 / 4 }
        static var tallAspect: CGFloat { 2 / 3 }
        static var verticalAspect: CGFloat { 9 / 16 }
        static var wideAspect: CGFloat { 16 / 9 }
        static var tileAspect: CGFloat { 16 / 10 }
        static var squareAspect: CGFloat { 1 }
        static var standard: CGSize { CGSize(width: 132, height: 132 / aspect) }
        static func gridColumns(containerWidth: CGFloat, spacing: CGFloat = 10,
                                minCols: Int = 3) -> Int {
            max(minCols, Int(((containerWidth + spacing) / (standard.width + spacing)).rounded()))
        }
        enum Wide {
            static var gridTargetWidth: CGFloat { 240 }
        }
        enum Square {
            static var audioRow: CGSize { CGSize(width: 64, height: 64) }
        }
        enum Ranked {
            static func cardWidth(wide: Bool) -> CGFloat { wide ? 168 : 154 }
            static var posterLeading: CGFloat { 34 }
            static var numeralWidth: CGFloat { 39 }
            static var numeralBottomDrop: CGFloat { 7 }
            static var numeralFontSize: CGFloat { 58 }
        }
        enum Shelf {
            static func posterWidth(wide: Bool) -> CGFloat { Poster.standard.width }
            static func squareWidth(wide: Bool) -> CGFloat { wide ? 156 : 138 }
            static func wideWidth(wide: Bool, container: CGFloat) -> CGFloat {
                wide ? 304 : min(268, container * 0.70)
            }
        }
    }
}

enum ContentSizedSheet {
    /// 最小高度：免登录模式那种只有状态卡+一句说明的内容也不至于太扁。
    static let minHeight: CGFloat = 220
    /// 首次呈现（还没量到内容）的估算高度，量到后立即收敛。
    static let initialHeight: CGFloat = 340
    /// 最大占屏比：账号再多也留一点背景，超出部分在 sheet 内滚动，
    /// 并保留 .large detent 可拖满。
    static let maxScreenFraction: CGFloat = 0.86

    static func height(content: CGFloat, chrome: CGFloat) -> CGFloat {
        min(max(content + chrome, minHeight),
            UIScreen.main.bounds.height * maxScreenFraction)
    }
}

struct SheetContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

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
struct DSPosterCard<Cover: View, CoverOverlay: View, Footer: View>: View {
    enum Variant {
        case portrait
        case landscape
        case tile
        case ranked(Int)
    }

    var variant: Variant = .portrait
    var aspect: CGFloat = DS.Poster.aspect
    var title: String
    var subtitle: String = ""
    /// subtitle 为空也占一行（网格等高，Mode 卡口径）。
    var reserveSubtitle: Bool = false
    var titleLines: Int = 1
    var reserveTitleLines: Bool = false
    var titleSize: CGFloat = 14
    var titleWeight: Font.Weight = .semibold
    var subtitleSize: CGFloat = 12
    var ink: Color = STVTheme.text
    var subInk: Color = STVTheme.secondary
    var coverCorner: CGFloat = DS.Radius.md
    var fixedWidth: CGFloat? = nil
    var accessibilityLabel: String? = nil
    @ViewBuilder var cover: Cover
    @ViewBuilder var coverOverlay: CoverOverlay
    @ViewBuilder var footer: Footer
    @Environment(\.stvCardOpacity) private var cardOpacity

    private var isTile: Bool {
        if case .tile = variant { return true }
        return false
    }
    private var rank: Int? {
        if case .ranked(let r) = variant { return r }
        return nil
    }
    private var textLeading: CGFloat {
        if let _ = rank { return DS.Poster.Ranked.posterLeading + 2 }
        return isTile ? 8 : 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay { cover }
                    .overlay { coverOverlay }
                    .clipShape(RoundedRectangle(cornerRadius: isTile ? 0 : coverCorner,
                                                style: .continuous))
                    .padding(.leading, rank == nil ? 0 : DS.Poster.Ranked.posterLeading)
                if let rank {
                    DSPosterRankedNumeral(rank: rank)
                        .frame(width: DS.Poster.Ranked.numeralWidth,
                               height: DS.Poster.Ranked.numeralFontSize * 1.2)
                        .offset(y: DS.Poster.Ranked.numeralBottomDrop)
                        .accessibilityHidden(true)
                }
            }
            Text(title.isEmpty ? "未命名" : title)
                .font(.stv(titleSize, weight: titleWeight))
                .foregroundStyle(ink)
                .lineLimit(titleLines, reservesSpace: reserveTitleLines)
                .multilineTextAlignment(.leading)
                .padding(.leading, textLeading)
                .padding(.trailing, isTile ? 8 : 0)
                .padding(.top, 7)
            if !subtitle.isEmpty || reserveSubtitle {
                Text(subtitle.isEmpty ? " " : subtitle)
                    .font(.stv(subtitleSize))
                    .foregroundStyle(subInk)
                    .lineLimit(1)
                    .padding(.leading, textLeading)
                    .padding(.trailing, isTile ? 8 : 0)
                    .padding(.top, 2)
            }
            footer
                .padding(.leading, isTile ? 8 : textLeading)
                .padding(.trailing, isTile ? 8 : 0)
        }
        .padding(.bottom, isTile ? 9 : 0)
        .frame(width: fixedWidth, alignment: .leading)
        .background(isTile ? STVTheme.surface(opacity: cardOpacity) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: isTile ? 10 : 0, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: accessibilityLabel == nil ? .contain : .combine)
        .accessibilityLabel(accessibilityLabel ?? title)
    }
}

/// 描边镂空排名数字（原 ModeBrowseKit RankedNumeralLabel，收进卡组件）：
/// SwiftUI Text 无描边，用 UILabel NSAttributedString stroke，
/// monospacedDigit heavy 58、右对齐、10 自动缩进 39 宽框。
struct DSPosterRankedNumeral: UIViewRepresentable {
    let rank: Int
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.textAlignment = .right
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.62
        label.lineBreakMode = .byClipping
        label.backgroundColor = .clear
        label.isAccessibilityElement = false
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let isDark = scheme == .dark
        let ink = UIColor(STVTheme.text)
        let fill = isDark ? UIColor(white: 1, alpha: 0.10) : ink.withAlphaComponent(0.08)
        let stroke = isDark ? UIColor(white: 1, alpha: 0.44) : ink.withAlphaComponent(0.34)
        label.attributedText = NSAttributedString(
            string: "\(rank)",
            attributes: [
                .font: UIFont.monospacedDigitSystemFont(
                    ofSize: DS.Poster.Ranked.numeralFontSize, weight: .heavy),
                .foregroundColor: fill,
                .strokeColor: stroke,
                .strokeWidth: -2.0,
            ])
    }
}

// MARK: - 骨架（收敛批4：镜像真实布局）

/// 海报卡骨架：封面 + 标题行 + 副标题行，与 DSPosterCard 同几何
/// （标题距封面 7、副行距标题 2），加载完成不跳版。
struct DSSkeletonCard: View {
    var aspect: CGFloat = DS.Poster.aspect
    var corner: CGFloat = DS.Radius.md
    /// 横版 tile 卡骨架带页脚行（头像+作者），与 ModeLandscapeCard 等高。
    var tileFooter: Bool = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShimmerBlock(corner: corner).aspectRatio(aspect, contentMode: .fit)
            ShimmerBlock(corner: DS.Radius.xs).frame(height: 12)
                .frame(maxWidth: 90).padding(.top, 7)
            ShimmerBlock(corner: DS.Radius.xs).frame(width: 60, height: 10)
                .padding(.top, 4)
            if tileFooter {
                HStack(spacing: 5) {
                    ShimmerBlock(corner: 8).frame(width: 16, height: 16)
                    ShimmerBlock(corner: DS.Radius.xs).frame(width: 64, height: 10)
                    Spacer(minLength: 0)
                }
                .padding(.top, 6)
            }
        }
        .accessibilityHidden(true)
    }
}

/// 手绘波浪下划线（选中态 tab 点睛件）：与官方 UnderlineTabLabel 同款
/// YMScribbleUnderline 涂鸦波浪，描边由调用方给。
struct DSHandDrawnUnderline: Shape {
    func path(in rect: CGRect) -> Path {
        YMScribbleUnderline().path(in: rect)
    }
}

/// 1.0.84 SharedRemoteImage 的垫片：走 1.0.59 CoverImage 共享缓存；
/// contentMode .fit 时完整显示（台标），.fill 裁剪填充。
struct SharedRemoteImage<Placeholder: View>: View {
    let url: String?
    var headers: [String: String] = [:]
    var corner: CGFloat = 0
    var maxPixelSize: Int? = nil
    var fallback: String? = nil
    var contentMode: ContentMode = .fill
    let placeholder: (CoverPhase) -> Placeholder
    @State private var image: UIImage?
    @State private var failed = false

    init(url: String?, headers: [String: String] = [:], corner: CGFloat = 0,
         maxPixelSize: Int? = nil, fallback: String? = nil, contentMode: ContentMode = .fill,
         @ViewBuilder placeholder: @escaping (CoverPhase) -> Placeholder) {
        self.url = url; self.headers = headers; self.corner = corner
        self.maxPixelSize = maxPixelSize; self.fallback = fallback
        self.contentMode = contentMode; self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                ZStack {
                    STVTheme.elevated(opacity: 1)
                    placeholder(failed ? .failed : .loading)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: "\(url ?? "")|\(fallback ?? "")") { await load() }
    }

    private func load() async {
        for u in [url ?? "", fallback ?? ""] where !u.isEmpty {
            if let hit = CoverStore.shared.cachedImage(url: u, maxPixelSize: maxPixelSize) {
                image = hit; return
            }
            if let loaded = try? await CoverStore.shared.image(url: u, headers: headers, maxPixelSize: maxPixelSize) {
                if !Task.isCancelled { image = loaded }
                return
            }
        }
        if image == nil { failed = true }
    }
}

extension View {
    func contentSizedSheetHeight(_ height: Binding<CGFloat>, chrome: CGFloat) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: SheetContentHeightKey.self, value: geo.size.height)
        })
        .onPreferenceChange(SheetContentHeightKey.self) { content in
            guard content > 0 else { return }
            let target = ContentSizedSheet.height(content: content, chrome: chrome).rounded()
            if abs(target - height.wrappedValue) > 12 {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { height.wrappedValue = target }
            }
        }
    }
}

extension Notification.Name {
    static let stvOpenPlatformTools = Notification.Name("stvOpenPlatformTools")
}

enum CoverURL {
    /// 不经网络、原样透传的内部 scheme（插件图/本地文件/Telegram/DEBUG fixture）。
    private static let passthrough = ["idjimg://", "file://", "tdfile://", "fixture://"]

    static func normalize(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        // BOM / 零宽字符常混在抓取的 URL 里，URL(string:) 直接判 nil。
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}\u{200B}\u{200C}\u{200D}"))
        // 引号包裹（JSON/HTML 残留）与转义斜杠、HTML 实体（&amp; 毁掉签名 query）。
        if text.count >= 2, (text.hasPrefix("\"") && text.hasSuffix("\"")) || (text.hasPrefix("'") && text.hasSuffix("'")) {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        text = text.replacingOccurrences(of: "\\/", with: "/")
        if text.contains("&") { text = HTML.unescape(text) }
        guard !text.isEmpty, !isPlaceholder(text) else { return nil }
        let lower = text.lowercased()
        if passthrough.contains(where: { lower.hasPrefix($0) }) {
            // 本地文件路径可能含空格/中文，URL(string:) 会判 nil 后误入网络下载。
            return lower.hasPrefix("file://") ? percentEncode(text) : text
        }
        if lower.hasPrefix("data:image/") { return text }
        if text.hasPrefix("//") { text = "https:" + text }
        // scheme 大小写不一（HTTP://…）：统一小写，host/path 大小写敏感不动。
        if let sep = text.range(of: "://") {
            let scheme = text[..<sep.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else { return nil }
            text = scheme + String(text[sep.lowerBound...])
        } else {
            return nil // 相对路径/裸域名：无 base 不可达
        }
        let encoded = percentEncode(text)
        guard let url = URL(string: encoded), let host = url.host, !host.isEmpty else { return nil }
        return encoded
    }

    /// 懒加载占位图（blank.gif 等）不是封面：显示出来就是一块空白/透明图，
    /// 判空走失败占位（或 fallback 封面）反而有图。只认明确的占位文件名。
    static func isPlaceholder(_ raw: String) -> Bool {
        let path = raw.lowercased().split(separator: "?").first.map(String.init) ?? ""
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        let stem = name.split(separator: ".").first.map(String.init) ?? name
        return ["blank", "spacer", "transparent", "loading", "lazyload", "1x1", "pixel", "grey", "gray"].contains(stem)
            && ["gif", "png", "jpg", "jpeg", "webp", "svg"].contains(name.split(separator: ".").last.map(String.init) ?? "")
    }

    /// 空格/中文/竖线等非法字符编码，已有 %XX 不二次编码（签名 URL 不能动）。
    private static func percentEncode(_ text: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=")
        var out = ""
        out.reserveCapacity(text.count)
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "%" {
                let a = text.index(after: i)
                if a < text.endIndex, text[a].isHexDigit {
                    let b = text.index(after: a)
                    if b < text.endIndex, text[b].isHexDigit {
                        out.append(contentsOf: text[i...b]); i = text.index(after: b); continue
                    }
                }
                out += "%25"; i = a; continue
            }
            if ch.isASCII, allowed.contains(ch) { out.append(ch) }
            else { for byte in String(ch).utf8 { out += String(format: "%%%02X", byte) } }
            i = text.index(after: i)
        }
        return out
    }

    /// 首选失败后依次可试的等价地址（同图异路）：http↔https 互换、
    /// iOS16 解不了的 .avif/.svg（及个别坏 .webp）换 .jpg 兄弟文件、
    /// 签名过期（auth/expires/token 类 query）去掉 query 试公开对象。
    /// 只在首选失败后用，签名因此失效也只是多一次有界请求。
    static func variants(of url: String) -> [String] {
        var schemeFlip: String?
        var extSwap: [String] = []
        var queryStrip: String?
        if url.hasPrefix("http://") { schemeFlip = "https://" + url.dropFirst(7) }
        else if url.hasPrefix("https://") { schemeFlip = "http://" + url.dropFirst(8) }
        if var comps = URLComponents(string: url) {
            let ext = (comps.path as NSString).pathExtension.lowercased()
            if ["avif", "svg", "webp", "heic", "heif"].contains(ext) {
                comps.path = (comps.path as NSString).deletingPathExtension + ".jpg"
                if let s = comps.string { extSwap.append(s) }
                if comps.scheme == "https" { comps.scheme = "http"; if let s = comps.string { extSwap.append(s) } }
            }
            if let q = comps.query?.lowercased(),
               ["auth", "expires", "expire", "token", "sign", "signature", "key-pair", "policy"].contains(where: { q.contains($0) }) {
                comps.query = nil
                queryStrip = comps.string
            }
        }
        // http 首选先升级 https；https 首选先换 .jpg 兄弟文件，降 http 放后面。
        let ordered = url.hasPrefix("http://")
            ? [schemeFlip].compactMap { $0 } + extSwap + [queryStrip].compactMap { $0 }
            : extSwap + [schemeFlip, queryStrip].compactMap { $0 }
        var out: [String] = []
        for s in ordered where s != url && !out.contains(s) { out.append(s) }
        return out
    }

    /// 失败是否值得退避重试：上游/网络瞬时错误重试，参数/未授权类不重试
    /// （插件未授权重试会反复弹域名授权）。
    static func isRetryable(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let e = error as? ProviderError {
            if case .upstream = e { return true }
            return false
        }
        if let e = error as? URLError {
            return ![.cancelled, .badURL, .unsupportedURL].contains(e.code)
        }
        return false
    }
}

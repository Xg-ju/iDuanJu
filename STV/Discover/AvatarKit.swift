import SwiftUI
import PhotosUI
import UIKit
import ImageIO

// 头像编辑体系：完整图片预览 + 图内形状裁剪框。
// 旧版「1:1 正方形视口 + 强制外接正方形缩放 + 硬钳制拖拽偏移 + 黑色画布底色」全部撤销，
// 预览不再裁掉原图，裁剪框只在图片实际边界内移动/缩放，导出直接用源图 + 归一化参数重新渲染。

// MARK: - 头像形状（只保留 5 种，均为单一闭合 Path）

enum AvatarShape: String, CaseIterable, Identifiable {
    case circle, rounded, flower, heart, diamond

    var id: String { rawValue }

    var title: String {
        switch self {
        case .circle: return "圆形"
        case .rounded: return "圆角方形"
        case .flower: return "花朵形"
        case .heart: return "爱心形"
        case .diamond: return "菱形"
        }
    }

    var symbol: String {
        switch self {
        case .circle: return "circle"
        case .rounded: return "app"
        case .flower: return "camera.macro"
        case .heart: return "heart"
        case .diamond: return "diamond"
        }
    }

    /// 兼容旧版本存下的方形 / 椭圆 / 星星 / 六边形 / 八边形 / 气泡：统一回落到圆形。
    static func sanitized(_ raw: String?) -> AvatarShape {
        guard let raw, let value = AvatarShape(rawValue: raw) else { return .circle }
        return value
    }
}

/// 头像裁剪蒙版：每种形状只产出一条闭合路径，描边时不会出现内部交叉线。
/// 缩略图、裁剪框、导出 PNG 全部复用这一套 Path，保证「看到的就是导出的」。
struct AvatarMaskShape: Shape {
    var kind: AvatarShape

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width, h = rect.height
        let cx = rect.midX, cy = rect.midY

        switch kind {
        case .circle:
            p.addEllipse(in: rect)

        case .rounded:
            p.addRoundedRect(in: rect, cornerSize: CGSize(width: min(w, h) * 0.28, height: min(w, h) * 0.28),
                             style: .continuous)

        case .flower:
            // 6 瓣：外半径与内半径交替，用二次贝塞尔连成平滑花边。
            let petals = 6
            let outer = min(w, h) * 0.5
            let inner = outer * 0.72
            for i in 0..<(petals * 2) {
                let angle = -CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(petals)
                let r = i % 2 == 0 ? outer : inner
                let pt = CGPoint(x: cx + cos(angle) * r, y: cy + sin(angle) * r)
                if i == 0 {
                    p.move(to: pt)
                } else {
                    let prevAngle = -CGFloat.pi / 2 + CGFloat(i - 1) * .pi / CGFloat(petals)
                    let mid = (angle + prevAngle) / 2
                    let controlR = (r + inner) / 2 * 1.12
                    let control = CGPoint(x: cx + cos(mid) * controlR, y: cy + sin(mid) * controlR)
                    p.addQuadCurve(to: pt, control: control)
                }
            }
            p.closeSubpath()

        case .heart:
            p.move(to: CGPoint(x: cx, y: rect.maxY))
            p.addCurve(to: CGPoint(x: rect.minX, y: rect.minY + h * 0.29),
                       control1: CGPoint(x: cx - w * 0.19, y: rect.maxY - h * 0.18),
                       control2: CGPoint(x: rect.minX, y: rect.minY + h * 0.55))
            p.addCurve(to: CGPoint(x: cx, y: rect.minY + h * 0.24),
                       control1: CGPoint(x: rect.minX, y: rect.minY + h * 0.02),
                       control2: CGPoint(x: cx - w * 0.12, y: rect.minY + h * 0.02))
            p.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY + h * 0.29),
                       control1: CGPoint(x: cx + w * 0.12, y: rect.minY + h * 0.02),
                       control2: CGPoint(x: rect.maxX, y: rect.minY + h * 0.02))
            p.addCurve(to: CGPoint(x: cx, y: rect.maxY),
                       control1: CGPoint(x: rect.maxX, y: rect.minY + h * 0.55),
                       control2: CGPoint(x: cx + w * 0.19, y: rect.maxY - h * 0.18))
            p.closeSubpath()

        case .diamond:
            p.move(to: CGPoint(x: cx, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: cy))
            p.addLine(to: CGPoint(x: cx, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: cy))
            p.closeSubpath()
        }

        return p
    }
}

// MARK: - 头像框
//
// 全部头像框对所有形状开放：选什么形状，框就沿该形状轮廓描边
// （AvatarFrameLayer 始终按当前 shape 的 AvatarMaskShape 画），不再有「仅某形状可用」。

enum AvatarFrame: String, CaseIterable, Identifiable {
    // 通用
    case none, solid, dashed, double, gradient, corner
    // 形状专属
    case circleRing, roundedFrame, floral, heart, diamond

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "无边框"
        case .solid: return "实线"
        case .dashed: return "虚线"
        case .double: return "双层"
        case .gradient: return "渐变"
        case .corner: return "角标"
        case .circleRing: return "圆环框"
        case .roundedFrame: return "圆角方框"
        case .floral: return "花朵框"
        case .heart: return "爱心框"
        case .diamond: return "菱形框"
        }
    }

    /// 全部框跟随任意形状轮廓，不再按形状筛选（保留此判断供旧调用点兼容，恒为真）。
    func supports(_ shape: AvatarShape) -> Bool { true }

    /// 可选的全部框（顺序按声明）。
    static func available(for shape: AvatarShape) -> [AvatarFrame] { allCases }

    /// 读持久化值：已选框一律保留（爱心形+任意框等旧数据正确显示）；
    /// 只有旧版本已删除的框（星星框 / 六边框等）才按形状回退默认。
    static func sanitized(_ raw: String?, shape: AvatarShape) -> AvatarFrame {
        guard let raw, let value = AvatarFrame(rawValue: raw) else {
            return shape == .circle ? .solid : .none
        }
        return value
    }

    /// 向外预留的画框空间（相对 size 的比例）：角标 / 双层 / 专属框的装饰永远不会被父视图裁掉。
    var overflow: CGFloat {
        switch self {
        case .none: return 0
        case .solid, .dashed: return 0.012
        case .gradient: return 0.035
        case .double: return 0.045
        case .corner: return 0.06
        case .circleRing, .roundedFrame, .floral, .heart, .diamond: return 0.065
        }
    }

    /// 内容安全区（相对 size 的比例）：头像内容不会压住框边，也不会被框缩得过小。
    var contentInset: CGFloat {
        switch self {
        case .none, .solid, .dashed: return 0
        case .gradient: return 0.012
        case .double: return 0.02
        case .corner: return 0.008
        case .circleRing, .roundedFrame, .floral, .heart, .diamond: return 0.02
        }
    }

    /// 小尺寸（列表 / 侧栏头像）自动简化装饰；42pt 的选择缩略图仍显示完整框。
    func simplified(for size: CGFloat) -> AvatarFrame {
        guard size < 34 else { return self }
        switch self {
        case .double, .corner, .gradient: return .solid
        default: return self
        }
    }
}

/// 在指定 rect 内绘制形状路径（用于裁剪框、按 size 内缩的框线）。
struct AvatarMaskInRect: Shape {
    let kind: AvatarShape
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        // 小尺寸下把内缩量收在矩形内部，避免出现负宽高的路径。
        let limit = max(min(rect.width, rect.height) / 2 - 1, 0)
        let value = min(max(inset, 0), limit)
        return AvatarMaskShape(kind: kind).path(in: rect.insetBy(dx: value, dy: value))
    }
}

/// 画在头像上方的框：描边贴合形状，装饰落在预留的 overflow 区里。
struct AvatarFrameLayer: View {
    let frame: AvatarFrame
    let shape: AvatarShape
    let size: CGFloat
    /// 形状矩形相对视图外框的内缩量（= overflow + contentInset 对应的像素）。
    var inset: CGFloat = 0

    private var effective: AvatarFrame { frame.simplified(for: size) }
    private var line: CGFloat { max(size * 0.018, 1) }

    var body: some View {
        Group {
            switch effective {
            case .none:
                EmptyView()
            case .solid:
                AvatarMaskInRect(kind: shape, inset: inset)
                    .stroke(STVTheme.glassBorderLine, lineWidth: line)
            case .dashed:
                AvatarMaskInRect(kind: shape, inset: inset)
                    .stroke(STVTheme.accentLine,
                            style: StrokeStyle(lineWidth: line, dash: [size * 0.08, size * 0.05]))
            case .double:
                ZStack {
                    AvatarMaskInRect(kind: shape, inset: inset)
                        .stroke(STVTheme.glassBorderLine, lineWidth: line)
                    AvatarMaskInRect(kind: shape, inset: inset + size * 0.06)
                        .stroke(STVTheme.accentLine, lineWidth: line)
                }
            case .gradient:
                AvatarMaskInRect(kind: shape, inset: inset)
                    .stroke(AngularGradient(colors: [STVTheme.accentPrimary, STVTheme.gold,
                                                     STVTheme.diamond, STVTheme.accentPrimary],
                                            center: .center),
                            lineWidth: line * 1.7)
            case .corner:
                ZStack(alignment: .bottomTrailing) {
                    AvatarMaskInRect(kind: shape, inset: inset)
                        .stroke(STVTheme.glassBorderLine, lineWidth: line)
                    Circle()
                        .fill(STVTheme.accentPrimary)
                        .frame(width: size * 0.16, height: size * 0.16)
                        .overlay(Image(systemName: "checkmark")
                            .font(.stv(size * 0.08, weight: .bold))
                            .foregroundStyle(STVTheme.accentOnPrimary))
                        .offset(x: -inset * 0.35, y: -inset * 0.35)
                }
            case .circleRing, .roundedFrame, .floral, .heart, .diamond:
                // 专属框：中性外圈 + 强调内圈，不再贴着别的形状画交叉线。
                ZStack {
                    AvatarMaskInRect(kind: shape, inset: inset)
                        .stroke(STVTheme.glassBorderLine, lineWidth: line)
                    if effective == .floral {
                        AvatarMaskInRect(kind: shape, inset: inset + line * 2)
                            .stroke(STVTheme.accentLine,
                                    style: StrokeStyle(lineWidth: line, dash: [size * 0.07, size * 0.045]))
                    } else {
                        AvatarMaskInRect(kind: shape, inset: inset + line * 2)
                            .stroke(STVTheme.accentLine, lineWidth: line * 1.1)
                    }
                    if effective == AvatarFrame.heart {
                        Image(systemName: "heart.fill")
                            .font(.stv(size * 0.1, weight: .semibold))
                            .foregroundStyle(STVTheme.favorite)
                            .offset(x: size * 0.3, y: -size * 0.3)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 裁剪参数（归一化，可持久化）

/// 裁剪框只记录「相对源图的归一化参数」：框边长 / 图片短边，框中心 / 图片宽高。
/// 这样同一份参数可以无损地在任意显示尺寸、任意导出像素下重建，不需要保存裁好的小图。
struct AvatarCropParams: Equatable {
    var scale: CGFloat
    var centerX: CGFloat
    var centerY: CGFloat

    /// 框边长 / 图片短边：0.28 太小会发糊，1.0 恰好是短边。
    static let minScale: CGFloat = 0.28
    static let maxScale: CGFloat = 1
    static let defaultScale: CGFloat = 0.84
    static let `default` = AvatarCropParams(scale: defaultScale, centerX: 0.5, centerY: 0.5)

    init(scale: CGFloat = AvatarCropParams.defaultScale, centerX: CGFloat = 0.5, centerY: CGFloat = 0.5) {
        self.scale = scale
        self.centerX = centerX
        self.centerY = centerY
    }

    var clampedScale: CGFloat { min(max(scale, Self.minScale), Self.maxScale) }

    /// 框必须完整落在图片内：中心按半边长的归一化长度收边，避免出现黑底/空白。
    func clamped(for imageSize: CGSize) -> AvatarCropParams {
        let scale = clampedScale
        guard imageSize.width > 1, imageSize.height > 1 else {
            return AvatarCropParams(scale: scale, centerX: centerX, centerY: centerY)
        }
        let side = scale * min(imageSize.width, imageSize.height)
        let halfU = min(0.5, side / 2 / imageSize.width)
        let halfV = min(0.5, side / 2 / imageSize.height)
        return AvatarCropParams(scale: scale,
                                centerX: min(max(centerX, halfU), 1 - halfU),
                                centerY: min(max(centerY, halfV), 1 - halfV))
    }

    func sideLength(in imageSize: CGSize) -> CGFloat {
        clampedScale * min(imageSize.width, imageSize.height)
    }

    /// 源图坐标（点 / 像素，取决于传入的 size）里的裁切正方形。
    func cropRect(in imageSize: CGSize) -> CGRect {
        let value = clamped(for: imageSize)
        let side = value.sideLength(in: imageSize)
        return CGRect(x: value.centerX * imageSize.width - side / 2,
                      y: value.centerY * imageSize.height - side / 2,
                      width: side,
                      height: side)
    }

    /// 判断「有没有被改过」，用于 Sheet 误触下滑保护。
    func isClose(to other: AvatarCropParams) -> Bool {
        abs(scale - other.scale) < 0.005
            && abs(centerX - other.centerX) < 0.002
            && abs(centerY - other.centerY) < 0.002
    }
}

// MARK: - 图像管线（方向 / 降采样 / 透明 PNG 导出）

enum AvatarImagePipeline {
    /// 主头像导出尺寸（透明 PNG）。需要更高清时传 1024。
    static let exportPixel: CGFloat = 512
    /// 账号卡片 / 侧栏 / 列表用的小缩略图缓存尺寸。
    static let thumbPixel: CGFloat = 160
    /// 编辑源图最长边上限，避免手机超大图吃内存。
    static let sourceMaxPixel: CGFloat = 2048

    /// 从相册数据读图：HEIC / JPEG / PNG 都走 ImageIO，顺带修正 EXIF 方向并降采样。
    static func preparedSource(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)?.orientedUp()
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(sourceMaxPixel),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)?.orientedUp()
        }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    /// 已经在内存里的图：修正方向并限制最长边。
    static func preparedSource(_ image: UIImage) -> UIImage {
        let upright = image.orientedUp()
        let maxSide = max(upright.size.width, upright.size.height)
        guard maxSide > sourceMaxPixel, maxSide > 1 else { return upright }
        let ratio = sourceMaxPixel / maxSide
        let target = CGSize(width: max(floor(upright.size.width * ratio), 1),
                            height: max(floor(upright.size.height * ratio), 1))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        // 透明底：源图带 alpha（例如旧版裁好的 PNG）时，缩放不会凭空压出黑角。
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            upright.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// 按归一化参数从源图裁出正方形（不带形状蒙版），缩略图直接复用。
    static func squareCrop(_ source: UIImage, params: AvatarCropParams) -> UIImage? {
        guard source.size.width > 1, source.size.height > 1, let cg = source.cgImage else { return nil }
        let rect = params.cropRect(in: source.size)
        let pixelScale = CGFloat(cg.width) / source.size.width
        var pixelRect = CGRect(x: rect.minX * pixelScale, y: rect.minY * pixelScale,
                               width: rect.width * pixelScale, height: rect.height * pixelScale).integral
        pixelRect = pixelRect.intersection(CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: CGFloat(cg.height)))
        guard pixelRect.width >= 1, pixelRect.height >= 1, let cropped = cg.cropping(to: pixelRect) else {
            return nil
        }
        return UIImage(cgImage: cropped, scale: 1, orientation: .up)
    }

    /// 导出：源图 + 参数重新渲染成像素正方形，形状外完全透明，不带任何底色。
    static func render(_ source: UIImage, params: AvatarCropParams, shape: AvatarShape, pixel: CGFloat) -> UIImage? {
        guard let square = squareCrop(source, params: params) else { return nil }
        let side = max(pixel, 1)
        let target = CGRect(x: 0, y: 0, width: side, height: side)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: target.size, format: format).image { ctx in
            ctx.cgContext.addPath(AvatarMaskShape(kind: shape).path(in: target).cgPath)
            ctx.cgContext.clip()
            square.draw(in: target)
        }
    }

    /// 顺时针旋转 90° 并烘焙进像素（宽高交换）。
    static func rotatedClockwise(_ image: UIImage) -> UIImage {
        let src = image.orientedUp()
        let target = CGSize(width: src.size.height, height: src.size.width)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: target.width / 2, y: target.height / 2)
            cg.rotate(by: .pi / 2)
            src.draw(in: CGRect(x: -src.size.width / 2, y: -src.size.height / 2,
                                width: src.size.width, height: src.size.height))
        }
    }

    /// 水平翻转并烘焙进像素。
    static func flippedHorizontally(_ image: UIImage) -> UIImage {
        let src = image.orientedUp()
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: src.size, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: src.size.width, y: 0)
            cg.scaleBy(x: -1, y: 1)
            src.draw(in: CGRect(origin: .zero, size: src.size))
        }
    }

    /// 缩略图降采样：只缩不放，避免拖动时拿 2048px 的图去画 40pt。
    static func resized(_ image: UIImage, to pixel: CGFloat) -> UIImage {
        guard image.size.width > pixel, image.size.width > 0, pixel > 1 else { return image }
        let ratio = pixel / image.size.width
        let target = CGSize(width: max(floor(image.size.width * ratio), 1),
                            height: max(floor(image.size.height * ratio), 1))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

extension UIImage {
    /// 把 EXIF 方向烘进像素，之后 size 与 cgImage 尺寸一致。
    func orientedUp() -> UIImage {
        guard imageOrientation != .up else { return self }
        let cgSize = cgImage.map { CGSize(width: $0.width, height: $0.height) } ?? size
        let swap = [UIImage.Orientation.left, .right, .leftMirrored, .rightMirrored].contains(imageOrientation)
        let logical = swap ? CGSize(width: cgSize.height, height: cgSize.width) : cgSize
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: logical, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: logical))
        }
    }
}

// MARK: - 通用头像视图

struct AvatarView: View {
    @ObservedObject private var store = LocalProfileStore.shared
    var image: UIImage? = nil
    var nickname: String = ""
    var size: CGFloat = 64
    var shapeOverride: AvatarShape? = nil
    var frameOverride: AvatarFrame? = nil

    private var kind: AvatarShape { shapeOverride ?? store.avatarShape }
    private var frame: AvatarFrame { frameOverride ?? store.avatarFrame }
    private var source: UIImage? {
        if let image { return image }
        if size <= 160, let thumb = store.avatarThumb { return thumb }
        return store.avatar
    }
    private var name: String { nickname.isEmpty ? store.nickname : nickname }
    private var inset: CGFloat { (frame.overflow + frame.contentInset) * size }
    private var inner: CGFloat { max(size - inset * 2, 1) }

    var body: some View {
        ZStack {
            if let source {
                Image(uiImage: source)
                    .resizable()
                    .scaledToFill()
                    .frame(width: inner, height: inner)
                    .clipShape(AvatarMaskShape(kind: kind))
            } else {
                LinearGradient(colors: [STVTheme.accentPrimary.opacity(0.85),
                                        STVTheme.accentPrimary.opacity(0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .frame(width: inner, height: inner)
                    .overlay(Text(String(name.prefix(1)))
                        .font(.stv(inner * 0.4, weight: .heavy))
                        .foregroundStyle(STVTheme.accentOnPrimary))
                    .clipShape(AvatarMaskShape(kind: kind))
            }
            AvatarFrameLayer(frame: frame, shape: kind, size: size, inset: inset)
        }
        .frame(width: size, height: size)
        .shadow(color: STVTheme.shadowSoft, radius: 6, y: 2)
    }
}

/// 无头像时用统一占位图标（不再出现「A」），供形状 / 头像框缩略图使用。
struct AvatarTile: View {
    var image: UIImage?
    var shape: AvatarShape
    var frame: AvatarFrame
    var size: CGFloat

    private var inset: CGFloat { (frame.overflow + frame.contentInset) * size }
    private var inner: CGFloat { max(size - inset * 2, 1) }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: inner, height: inner)
                    .clipShape(AvatarMaskShape(kind: shape))
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(STVTheme.textTertiary)
                    .frame(width: inner * 0.78, height: inner * 0.78)
                    .clipShape(AvatarMaskShape(kind: shape))
            }
            AvatarFrameLayer(frame: frame, shape: shape, size: size, inset: inset)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 小相机徽标（账号卡 / 编辑弹窗共用）

/// 头像编辑页右下角的小相机：半透明深色玻璃圆底 + 1.5pt 中性细描边 + 白色细线相机图标，外部无强调色。
/// 视觉直径 20～32pt，点击热区固定 44pt。
struct AvatarCameraBadge: View {
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
            Circle()
                .fill(Color.black.opacity(0.34))
            Image(systemName: "camera")
                .font(.stv(size * 0.44, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.94))
        }
        .frame(width: size, height: size)
        .overlay(
            // 中性描边：相机外部不带高亮/强调色。
            Circle().strokeBorder(Color.white.opacity(0.52), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }
}

// MARK: - 裁剪画布（完整图片预览 + 图内形状裁剪框）

/// - 图片按原图比例 scaledToFit 完整显示，画布底色用语义背景 / 毛玻璃，没有纯黑垫底；
/// - 当前形状叠加在裁剪框位置：框内正常亮度，框外半透明压暗但仍能看到完整图片；
/// - 单指拖动 / 双指缩放只改归一化参数，范围严格限制在图片实际边界内，图片外不响应手势；
/// - 双击 = 居中 + 默认缩放。
struct AvatarCropCanvas: View {
    var source: UIImage?
    var shape: AvatarShape
    @Binding var crop: AvatarCropParams
    /// 预览里按真实合成逻辑叠一层头像框（和卡片 / 缩略图一致），不再只给一个「选中态」光圈。
    var frame: AvatarFrame = .none
    var corner: CGFloat = 18

    @State private var dragOrigin: AvatarCropParams?
    @State private var pinchOrigin: AvatarCropParams?

    var body: some View {
        GeometryReader { geo in
            canvasBody(size: geo.size)
        }
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                STVTheme.bgElevated.opacity(0.55)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
            .stroke(STVTheme.glassBorderLine, lineWidth: 0.8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("头像预览，单指拖动移动裁剪框，双指缩放，双击复位")
    }

    @ViewBuilder
    private func canvasBody(size: CGSize) -> some View {
        let imageRect = fitRect(in: size)
        let cropRect = displayedCropRect(in: imageRect)
        if let source, imageRect.width > 1 {
            ZStack(alignment: .topLeading) {
                Image(uiImage: source)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: imageRect.width, height: imageRect.height)
                    .position(x: imageRect.midX, y: imageRect.midY)

                // 框外压暗：even-odd 镂空形状，框内即成品效果，框外明显变暗但仍可见原图。
                Color.black.opacity(0.55)
                    .frame(width: size.width, height: size.height)
                    .mask(
                        CropCutoutShape(kind: shape, hole: cropRect, area: imageRect)
                            .fill(Color.white, style: FillStyle(eoFill: true))
                    )

                FixedMaskPath(kind: shape, rect: cropRect)
                    .stroke(STVTheme.accentPrimary, lineWidth: 1.6)

                if frame != .none {
                    // 框的形状矩形必须与裁剪框完全重合：AvatarView 里图片内缩 inset、框画在 inset 处；
                    // 画布里图片铺满 cropRect，若仍按 cropRect 尺寸内缩，框会小一圈落在图片内部。
                    // 这里反推外框尺寸 outer，使 outer - 2*inset == cropRect.width，框贴合头像边缘。
                    let ratio = frame.overflow + frame.contentInset
                    let outer = ratio < 0.5 ? cropRect.width / (1 - ratio * 2) : cropRect.width
                    AvatarFrameLayer(frame: frame, shape: shape, size: outer,
                                     inset: ratio * outer)
                        .position(x: cropRect.midX, y: cropRect.midY)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(ImageAreaShape(rect: imageRect))
            // 与背景裁剪编辑器一致：拖动+双指缩放同时识别且优先于弹窗 ScrollView 滚动。
            .highPriorityGesture(SimultaneousGesture(
                dragGesture(imageSize: source.size, imageRect: imageRect),
                magnifyGesture(imageSize: source.size)
            ))
            .simultaneousGesture(TapGesture(count: 2).onEnded { reset() })
        } else {
            VStack(spacing: 8) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.stv(32, weight: .light))
                    .foregroundStyle(STVTheme.textTertiary)
                Text("还没有头像")
                    .font(.stv(13, weight: .medium))
                    .foregroundStyle(STVTheme.textSecondary)
                Text("点右下角相机，从相册选一张")
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            .frame(width: size.width, height: size.height)
        }
    }

    // MARK: 几何

    private func fitRect(in canvas: CGSize) -> CGRect {
        guard let source, source.size.width > 1, source.size.height > 1,
              canvas.width > 1, canvas.height > 1 else { return .zero }
        let aspect = source.size.width / source.size.height
        var w = canvas.width
        var h = canvas.height
        if aspect > canvas.width / canvas.height {
            h = w / aspect
        } else {
            w = h * aspect
        }
        return CGRect(x: (canvas.width - w) / 2, y: (canvas.height - h) / 2, width: w, height: h)
    }

    /// 把归一化参数换成当前显示坐标（裁剪框永远完整落在 imageRect 内）。
    private func displayedCropRect(in imageRect: CGRect) -> CGRect {
        guard imageRect.width > 1, imageRect.height > 1, let source else { return .zero }
        let value = crop.clamped(for: source.size)
        let side = value.scale * min(imageRect.width, imageRect.height)
        let center = CGPoint(x: imageRect.minX + value.centerX * imageRect.width,
                             y: imageRect.minY + value.centerY * imageRect.height)
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    // MARK: 手势

    private func dragGesture(imageSize: CGSize, imageRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard imageRect.width > 1 else { return }
                if dragOrigin == nil { dragOrigin = crop }
                guard let origin = dragOrigin else { return }
                var next = origin
                next.centerX = origin.centerX + value.translation.width / imageRect.width
                next.centerY = origin.centerY + value.translation.height / imageRect.height
                crop = next.clamped(for: imageSize)
            }
            .onEnded { _ in dragOrigin = nil }
    }

    private func magnifyGesture(imageSize: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                if pinchOrigin == nil { pinchOrigin = crop }
                guard let origin = pinchOrigin else { return }
                var next = origin
                next.scale = origin.clampedScale / max(value, 0.01)
                crop = next.clamped(for: imageSize)
            }
            .onEnded { _ in pinchOrigin = nil }
    }

    private func reset() {
        guard let source else { return }
        DS.tick()
        withAnimation(DS.motion(DS.select, reduce: false)) {
            crop = AvatarCropParams.default.clamped(for: source.size)
        }
    }
}

/// 图片内的区域（contentShape 用）：图片外的空白不响应点击/拖拽。
private struct ImageAreaShape: Shape {
    let rect: CGRect

    func path(in _: CGRect) -> Path {
        rect.width > 1 && rect.height > 1 ? Path(rect) : Path()
    }
}

/// 图片区域减去裁剪框：even-odd 填充后就是「图片内、框外」。
private struct CropCutoutShape: Shape {
    let kind: AvatarShape
    let hole: CGRect
    let area: CGRect

    func path(in _: CGRect) -> Path {
        var path = Path(area)
        path.addPath(AvatarMaskShape(kind: kind).path(in: hole))
        return path
    }
}

/// 固定 rect 的形状描边（裁剪框用）。
private struct FixedMaskPath: Shape {
    let kind: AvatarShape
    let rect: CGRect

    func path(in _: CGRect) -> Path {
        AvatarMaskShape(kind: kind).path(in: rect)
    }
}

// MARK: - 头像编辑草稿（切后台 / 拉起相册再返回都不丢）

/// 编辑中的草稿放在稳定单例里，而不是弹窗的局部 @State：
/// 切到别的 App、锁屏、拉起系统相册再回来，弹窗不会被重建，已选图 / 缩放 / 形状 / 头像框全都还在。
final class AvatarDraftStore: ObservableObject {
    static let shared = AvatarDraftStore()

    /// 这一份草稿是否还在编辑中（提交或取消后置 false，下次打开重新从已保存头像载入）。
    @Published var isActive = false
    @Published var source: UIImage?
    @Published var crop: AvatarCropParams = .default
    @Published var shape: AvatarShape = .circle
    @Published var frame: AvatarFrame = .none
    @Published var pickedNewImage = false
    @Published var clearedAvatar = false
    @Published var baselineCrop: AvatarCropParams = .default
    /// 本次编辑的基准图（打开时/换图时定格）：重置时恢复它，撤销旋转/翻转烘焙。
    @Published var baseSource: UIImage?

    func begin(source: UIImage?, crop: AvatarCropParams, shape: AvatarShape, frame: AvatarFrame) {
        self.source = source
        self.crop = crop
        self.shape = shape
        self.frame = frame
        pickedNewImage = false
        clearedAvatar = false
        baselineCrop = crop
        baseSource = source
        isActive = true
    }

    func finish() {
        isActive = false
        source = nil
        baseSource = nil
        pickedNewImage = false
        clearedAvatar = false
    }
}

// MARK: - 头像编辑弹窗（小窗口，不铺满全屏）

/// - 底部 Sheet 小窗，最大高度受限，保留安全边距；系统遮罩压暗底层页面，弹窗自身语义背景不透明穿透；
/// - 打开即基于已保存的源图 / 裁剪参数 / 形状 / 头像框继续调整；
/// - 换图只用右下角小相机，不再有整行「更换头像」大按钮；
/// - 形状 5 种，头像框全部可选并跟随形状轮廓；缩略图 56×56 统一容器、实时裁剪预览、选中态在容器外圈高亮。
struct AvatarEditorSheet: View {
    @ObservedObject private var store = LocalProfileStore.shared
    @ObservedObject private var theme = AppThemeStore.shared
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutMetrics) private var layout

    /// 编辑草稿放在稳定 Store 里：切后台 / 拉起系统相册再回来，弹窗与编辑进度都不丢。
    @ObservedObject private var draft = AvatarDraftStore.shared
    @State private var pickerItem: PhotosPickerItem?
    @State private var toast: String?
    @State private var errorText: String?
    /// 长按缩放的重复定时器。
    @State private var repeatTimer: Timer?

    // 以下读写都直接落到草稿 Store（View 自己不留临时状态）。
    private var source: UIImage? {
        get { draft.source }
        nonmutating set { draft.source = newValue }
    }
    private var crop: AvatarCropParams {
        get { draft.crop }
        nonmutating set { draft.crop = newValue }
    }
    private var shape: AvatarShape {
        get { draft.shape }
        nonmutating set { draft.shape = newValue }
    }
    private var frame: AvatarFrame {
        get { draft.frame }
        nonmutating set { draft.frame = newValue }
    }
    private var pickedNewImage: Bool {
        get { draft.pickedNewImage }
        nonmutating set { draft.pickedNewImage = newValue }
    }
    /// 本次弹窗里点了「恢复默认头像」：取消不落盘，完成时才真正清掉。
    private var clearedAvatar: Bool {
        get { draft.clearedAvatar }
        nonmutating set { draft.clearedAvatar = newValue }
    }
    /// 打开弹窗时的裁剪参数基线：只用于判断「有没有真的改过」。
    private var baselineCrop: AvatarCropParams {
        get { draft.baselineCrop }
        nonmutating set { draft.baselineCrop = newValue }
    }

    private var cropBinding: Binding<AvatarCropParams> {
        Binding(get: { draft.crop }, set: { draft.crop = $0 })
    }

    private var screenHeight: CGFloat { layout.height > 320 ? layout.height : 844 }
    private var previewHeight: CGFloat { min(max(screenHeight * 0.32, 210), 330) }
    private var sheetHeight: CGFloat { min(max(screenHeight * 0.8, 560), 700) }

    private var hasChanges: Bool {
        pickedNewImage
            || clearedAvatar
            || !crop.isClose(to: baselineCrop)
            || shape != store.avatarShape
            || frame != store.avatarFrame
    }

    var body: some View {
        sheetContent(croppedSquare)
    }

    private func sheetContent(_ cropped: UIImage?) -> some View {
        // 统一弹窗容器：标题栏固定在顶，只有中间内容滚动，卡片自带不透明表面。
        // 「无头像 / 已选图 / 裁剪中」都在同一个容器里换中间内容，不替换弹窗根视图，弹窗不会被解散。
        AppModalContainer(
            title: "头像",
            onCancel: {
                DS.tick()
                draft.finish()
                dismiss()
            },
            onConfirm: { commit() }
        ) {
            VStack(spacing: 0) {
                AvatarCropCanvas(source: source, shape: shape, crop: cropBinding, frame: frame)
                    .frame(height: previewHeight)
                    // iPad/宽屏收窄居中，形状框占满可用高度，两边不再大片空白。
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .bottomTrailing) { cameraButton.padding(10) }
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("profile.avatar.editor.preview")
                zoomRow
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                transformRow
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                VStack(spacing: 12) {
                    shapeSection(cropped)
                    frameSection(cropped)
                    resetSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
        }
        .presentationDetents([.height(sheetHeight)])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled(hasChanges)
        .onAppear(perform: loadExisting)
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                let image = data.flatMap { AvatarImagePipeline.preparedSource(from: $0) }
                await MainActor.run {
                    pickerItem = nil
                    guard let image else {
                        errorText = "这张图片读不出来（可能是损坏的 HEIC / JPEG / PNG），换一张再试。"
                        return
                    }
                    source = image
                    draft.baseSource = image
                    pickedNewImage = true
                    clearedAvatar = false
                    // 换图重置位置与缩放，保留当前形状与头像框（框跟随任意形状，无需回退）。
                    crop = AvatarCropParams.default.clamped(for: image.size)
                    toast = "已更换图片，可继续调整"
                }
            }
        }
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: 12)
        .onDisappear { stopZoomRepeat() }
        .alert("无法读取这张图片", isPresented: Binding(get: { errorText != nil },
                                                  set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
        .stvSheetColorScheme(theme.appearance.colorScheme ?? systemScheme)
    }

    // MARK: 右下角小相机

    private var cameraButton: some View {
        PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
            AvatarCameraBadge(size: 30)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更换头像图片")
        .accessibilityIdentifier("profile.avatar.editor.camera")
    }

    // MARK: 缩放滑块

    private var zoomRow: some View {
        HStack(spacing: 8) {
            // 图片缩小 / 放大：点按一档，长按连续步进（热区 44pt）。
            zoomStepButton("minus.magnifyingglass", zoomIn: false)
            Slider(value: scaleBinding, in: AvatarCropParams.minScale...AvatarCropParams.maxScale)
                .tint(STVTheme.accentPrimary)
                .disabled(source == nil)
                .accessibilityLabel("裁剪框大小")
            zoomStepButton("plus.magnifyingglass", zoomIn: true)
            Button {
                resetCrop()
            } label: {
                Text("重置")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(source == nil ? STVTheme.textTertiary : STVTheme.accentPrimary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(source == nil)
            .accessibilityLabel("重置居中与默认缩放")
        }
    }

    // MARK: 旋转 / 翻转

    private var transformRow: some View {
        HStack(spacing: 10) {
            transformButton("旋转", icon: "rotate.right") { rotateSource() }
            transformButton("翻转", icon: "arrow.left.and.right") { flipSource() }
        }
    }

    private func transformButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.stv(13, weight: .medium))
                .foregroundStyle(source == nil ? STVTheme.textTertiary : STVTheme.text)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(STVTheme.glass, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(source == nil)
        .accessibilityLabel(title)
    }

    /// 顺时针旋转 90°：烘焙进编辑图，裁剪中心随之旋转（(x,y) -> (1-y, x)），框大小不变。
    private func rotateSource() {
        guard let current = source else { return }
        let rotated = AvatarImagePipeline.rotatedClockwise(current)
        source = rotated
        pickedNewImage = true
        clearedAvatar = false
        var next = crop
        next.centerX = 1 - crop.centerY
        next.centerY = crop.centerX
        crop = next.clamped(for: rotated.size)
    }

    /// 水平翻转：烘焙进编辑图，裁剪中心左右镜像。
    private func flipSource() {
        guard let current = source else { return }
        let flipped = AvatarImagePipeline.flippedHorizontally(current)
        source = flipped
        pickedNewImage = true
        clearedAvatar = false
        var next = crop
        next.centerX = 1 - crop.centerX
        crop = next.clamped(for: flipped.size)
    }

    /// 缩放步进：点按走一档，长按连续走；`+` 放大图片（框变小），`−` 缩小图片（框变大）。
    private func zoomStepButton(_ symbol: String, zoomIn: Bool) -> some View {
        Button {
            nudgeScale(zoomIn ? -1 : 1)
        } label: {
            Image(systemName: symbol)
                .font(.stv(13, weight: .semibold))
                .foregroundStyle(source == nil ? STVTheme.textTertiary : STVTheme.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(source == nil)
        .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 60, pressing: { pressing in
            if pressing { startZoomRepeat(zoomIn: zoomIn) } else { stopZoomRepeat() }
        }, perform: {})
        .accessibilityLabel(zoomIn ? "放大图片" : "缩小图片")
    }

    private func startZoomRepeat(zoomIn: Bool) {
        stopZoomRepeat()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
            Task { @MainActor in self.nudgeScale(zoomIn ? -1 : 1) }
        }
    }

    private func stopZoomRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    private func nudgeScale(_ direction: Int) {
        guard source != nil, direction != 0 else { return }
        let step: CGFloat = 0.03
        let next = min(max(crop.clampedScale + (direction > 0 ? step : -step),
                           AvatarCropParams.minScale), AvatarCropParams.maxScale)
        guard abs(next - crop.clampedScale) > 0.0001 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var value = crop
        value.scale = next
        crop = source.map { value.clamped(for: $0.size) } ?? value
    }

    private var scaleBinding: Binding<CGFloat> {
        Binding(
            get: { crop.clampedScale },
            set: { value in
                var next = crop
                next.scale = value
                crop = source.map { next.clamped(for: $0.size) } ?? next
            }
        )
    }

    // MARK: 形状（5 种）

    private func shapeSection(_ thumb: UIImage?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("形状")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.textSecondary)
                Spacer(minLength: 0)
                Text("5 种")
                    .font(.stv(10))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AvatarShape.allCases) { item in
                        Button {
                            DS.tick()
                            withAnimation(DS.motion(DS.select, reduce: false)) { shape = item }
                        } label: {
                            VStack(spacing: 4) {
                                ShapeThumb(shape: item, image: thumb, selected: shape == item)
                                Text(item.title)
                                    .font(.stv(9.5, weight: shape == item ? .semibold : .regular))
                                    .foregroundStyle(shape == item ? STVTheme.accentPrimary : STVTheme.textTertiary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                    .frame(width: 56)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("形状 \(item.title)")
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
            }
        }
        .padding(12)
        .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
    }

    // MARK: 头像框（全部跟随当前形状轮廓）

    private func frameSection(_ thumb: UIImage?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("头像框")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.textSecondary)
                Spacer(minLength: 0)
                Text("\(AvatarFrame.allCases.count) 种 · 跟随形状")
                    .font(.stv(10))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(AvatarFrame.available(for: shape)) { item in
                        Button {
                            DS.tick()
                            withAnimation(DS.motion(DS.select, reduce: false)) { frame = item }
                        } label: {
                            VStack(spacing: 5) {
                                FrameThumb(frame: item, shape: shape, image: thumb, selected: frame == item)
                                Text(item.title)
                                    .font(.stv(10, weight: frame == item ? .semibold : .regular))
                                    .foregroundStyle(frame == item ? STVTheme.accentPrimary : STVTheme.textTertiary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                    .frame(width: 64)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("头像框 \(item.title)")
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)
            }
        }
        .padding(12)
        .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
    }

    // MARK: 恢复

    private var resetSection: some View {
        HStack(spacing: 10) {
            resetButton(title: "恢复默认头像", tint: STVTheme.danger) {
                DS.tick()
                // 只改弹窗内状态；点「完成」才清掉本机头像，点「取消」不会误删。
                source = nil
                pickedNewImage = false
                clearedAvatar = true
                crop = .default
                toast = "将恢复默认头像，记得点完成"
            }
            resetButton(title: "恢复默认形状 / 框", tint: STVTheme.textSecondary) {
                DS.tick()
                withAnimation(DS.motion(DS.select, reduce: false)) {
                    shape = .circle
                    frame = .solid
                }
                toast = "已恢复默认形状与头像框"
            }
        }
    }

    private func resetButton(title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.stv(13, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(STVTheme.glassBackground, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: 状态

    /// 当前裁剪结果的实时预览：五个形状缩略图和头像框缩略图共用同一张正方形裁切（已降到缩略图尺寸）。
    private var croppedSquare: UIImage? {
        guard let source else { return nil }
        guard let cropped = AvatarImagePipeline.squareCrop(source, params: crop) else { return nil }
        return AvatarImagePipeline.resized(cropped, to: AvatarImagePipeline.thumbPixel)
    }

    private func loadExisting() {
        // 草稿还在（比如刚从相册 / 后台回来）：什么都不做，直接接着编辑。
        guard !draft.isActive else { return }
        let savedShape = store.avatarShape
        let savedFrame = AvatarFrame.sanitized(store.avatarFrame.rawValue, shape: savedShape)
        // 优先用源图 + 上次归一化参数继续编辑；
        // 老数据只剩裁好的成品小图时，用它当源图（框取满整张，先保持原观感）。
        var startSource: UIImage?
        var startCrop = store.avatarCrop
        if let savedSource = store.avatarSource {
            startSource = savedSource
            startCrop = store.avatarCrop.clamped(for: savedSource.size)
        } else if let legacy = store.avatar {
            startSource = legacy
            startCrop = AvatarCropParams(scale: 1, centerX: 0.5, centerY: 0.5)
        }
        draft.begin(source: startSource, crop: startCrop, shape: savedShape, frame: savedFrame)
    }

    /// 重置：恢复基准图（撤销旋转/翻转）+ 居中默认缩放。
    private func resetCrop() {
        guard source != nil else { return }
        DS.tick()
        if let base = draft.baseSource { source = base }
        guard let restored = source else { return }
        withAnimation(DS.motion(DS.select, reduce: false)) {
            crop = AvatarCropParams.default.clamped(for: restored.size)
        }
    }

    private func commit() {
        defer { draft.finish() }
        guard let source, !clearedAvatar else {
            if clearedAvatar { store.removeAvatar() }
            store.avatarShape = shape
            store.avatarFrame = frame
            dismiss()
            return
        }
        store.commitAvatar(source: source, crop: crop, shape: shape, frame: frame)
        DS.tick()
        dismiss()
    }
}

// MARK: - 缩略图（56×56 统一容器）

/// 形状缩略图：统一 56×56 外接容器，内部 34pt 实时裁剪预览；选中态只加容器外圈，不放大内部图形。
private struct ShapeThumb: View {
    let shape: AvatarShape
    let image: UIImage?
    let selected: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? STVTheme.accentSoft : STVTheme.glass)
            AvatarTile(image: image, shape: shape, frame: .none, size: 40)
        }
        .frame(width: 56, height: 56)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(selected ? STVTheme.accentPrimary : STVTheme.glassBorderLine,
                    lineWidth: selected ? 1.6 : 0.7))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// 头像框缩略图：64×64 容器（比形状图大一号，框的细节看得清），框按 overflow 预留空间，装饰不被裁。
private struct FrameThumb: View {
    let frame: AvatarFrame
    let shape: AvatarShape
    let image: UIImage?
    let selected: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? STVTheme.accentSoft : STVTheme.glass)
            AvatarTile(image: image, shape: shape, frame: frame, size: 50)
        }
        .frame(width: 64, height: 64)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(selected ? STVTheme.accentPrimary : STVTheme.glassBorderLine,
                    lineWidth: selected ? 1.6 : 0.7))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

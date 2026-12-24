import SwiftUI
import PhotosUI
import UIKit
import ImageIO

// 头像编辑体系：完整图片预览 + 图内形状裁剪框。
// 旧版「1:1 正方形视口 + 强制外接正方形缩放 + 硬钳制拖拽偏移 + 黑色画布底色」全部撤销，
// 预览不再裁掉原图，裁剪框只在图片实际边界内移动/缩放，导出直接用源图 + 归一化参数重新渲染。

// MARK: - 头像形状（圆形 / 圆角方形，均为单一闭合 Path；选择入口在自定义外观页）

enum AvatarShape: String, CaseIterable, Identifiable {
    case circle, rounded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .circle: return "圆形"
        case .rounded: return "圆角方形"
        }
    }

    var symbol: String {
        switch self {
        case .circle: return "circle"
        case .rounded: return "app"
        }
    }

    /// 兼容旧存量：已下线的花朵 / 菱形转圆角方形；爱心形及更早的方形 / 椭圆 / 星星等回落圆形。
    static func sanitized(_ raw: String?) -> AvatarShape {
        if raw == "flower" || raw == "diamond" { return .rounded }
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


        }

        return p
    }
}

// MARK: - 头像框（无边框 / 彩虹 / 自定义上传 PNG，选择入口在自定义外观页）
//
// 彩虹框沿当前形状轮廓描边（AvatarFrameLayer 按 shape 的 AvatarMaskShape 画）；
// 自定义框是用户上传的透明 PNG，整图叠在头像上方，头像内缩到中间约 80%。

enum AvatarFrame: String, CaseIterable, Identifiable {
    case none, gradient, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "无边框"
        case .gradient: return "彩虹"
        case .custom: return "自定义"
        }
    }

    /// 两种框都跟随任意形状轮廓（保留此判断供旧调用点兼容，恒为真）。
    func supports(_ shape: AvatarShape) -> Bool { true }

    static func available(for shape: AvatarShape) -> [AvatarFrame] { allCases }

    /// 读持久化值：无边框保持无边框；已下线的装饰框 / 单色框一律映射到彩虹
    /// （原来有框的继续有框）；更早映射为无框的角标 / 圆角方框保持无框；
    /// 无存量时圆形默认彩虹、圆角方形默认无边框（与旧默认观感一致）。
    static func sanitized(_ raw: String?, shape: AvatarShape) -> AvatarFrame {
        switch raw {
        case "none", "corner", "roundedFrame":
            return .none
        case "gradient":
            return .gradient
        case "custom":
            // 自定义框图缺失时由 store 在启动/还原时回落，这里先保留选择。
            return .custom
        case .some(let value) where !value.isEmpty:
            return .gradient
        default:
            return shape == .circle ? .gradient : .none
        }
    }

    /// 向外预留的画框空间（相对 size 的比例），彩虹描边不会被父视图裁掉；
    /// 自定义 PNG 占满外框、头像内缩到中间约 80%，装饰件才有地方放。
    var overflow: CGFloat {
        switch self {
        case .none: return 0
        case .gradient: return 0.035
        case .custom: return 0.10
        }
    }

    /// 内容安全区（相对 size 的比例）。
    var contentInset: CGFloat { self == .gradient ? 0.012 : 0 }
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

/// 画在头像上方的框：无边框什么都不画；彩虹沿形状轮廓做渐变描边；
/// 自定义把用户上传的透明 PNG 整图叠上（观察 store，上传/删除后全站头像即时跟随）。
struct AvatarFrameLayer: View {
    @ObservedObject private var store = LocalProfileStore.shared
    let frame: AvatarFrame
    let shape: AvatarShape
    let size: CGFloat
    /// 形状矩形相对视图外框的内缩量（= overflow + contentInset 对应的像素）。
    var inset: CGFloat = 0

    /// 描边按显示尺寸动态调细：小头像 1pt 起、大预览封顶，避免粗边压图。
    private var line: CGFloat { min(max(size * 0.014, 1), 2.5) }

    var body: some View {
        ZStack {
            if frame == .gradient {
                AvatarMaskInRect(kind: shape, inset: inset)
                    .stroke(AngularGradient(colors: [STVTheme.accentPrimary, STVTheme.gold,
                                                     STVTheme.diamond, STVTheme.accentPrimary],
                                            center: .center),
                            lineWidth: line * 1.4)
            }
            if frame == .custom, let image = store.customFrameImage {
                // 按头像形状适配裁切：蒙版是外扩 6% 的当前形状轮廓，
                // 方形 PNG 的四角按圆形/圆角方形切掉，边缘装饰（皇冠等）不被削。
                // 改形状时这里自动跟随，同一张框图两种形状都贴合。
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(AvatarFrameClipShape(kind: shape))
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 自定义框的形状适配蒙版：当前形状轮廓外扩 6% 后裁切。
/// 圆形头像时方形框图的四角被圆切掉，圆角方形时按圆角切，装饰件在边缘中段不受影响。
struct AvatarFrameClipShape: Shape {
    let kind: AvatarShape

    func path(in rect: CGRect) -> Path {
        let expand = min(rect.width, rect.height) * 0.06
        return AvatarMaskShape(kind: kind)
            .path(in: rect.insetBy(dx: -expand, dy: -expand))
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

    /// 自定义头像框校验 + 归一化：必须是 PNG、带透明通道、中心透明（否则会把头像整个盖住），
    /// 最长边压到 1024。返回 (图, 错误文案)，二选一。
    static func customFrameImage(from data: Data) -> (image: UIImage?, error: String?) {
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count > pngMagic.count, Array(data.prefix(pngMagic.count)) == pngMagic else {
            return (nil, "只支持 PNG 图片，请选一张透明底的 PNG 头像框。")
        }
        guard let raw = UIImage(data: data), raw.size.width >= 64, raw.size.height >= 64 else {
            return (nil, "这张图读不出来或太小（至少 64×64），换一张试试。")
        }
        let upright = raw.orientedUp()
        guard let cg = upright.cgImage,
              [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(cg.alphaInfo) else {
            return (nil, "这张 PNG 没有透明通道，叠上去会盖住头像。请用透明底的头像框图。")
        }
        // 采样 alpha：中心必须透明、整体要有足够透明区，才是合格的「框」。
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        if drawn {
            let centerAlpha = pixels[((side / 2) * side + side / 2) * 4 + 3]
            var transparent = 0
            for i in stride(from: 3, to: pixels.count, by: 4) where pixels[i] < 128 { transparent += 1 }
            if centerAlpha > 200 || transparent < side * side / 20 {
                return (nil, "这张图中间不透明，叠上去会盖住头像。请用中间镂空的透明 PNG 头像框。")
            }
        }
        // 归一化：先居中裁成正方形（框图与头像同为方形坐标系，非方形图不拉伸变形），
        // 再把边长压到 1024，透明底保留。
        let squareSide = min(upright.size.width, upright.size.height)
        let squareRect = CGRect(x: (upright.size.width - squareSide) / 2,
                                y: (upright.size.height - squareSide) / 2,
                                width: squareSide, height: squareSide)
        let square: UIImage
        let pixelRect = squareRect.integral.intersection(
            CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: CGFloat(cg.height)))
        if pixelRect.width >= 1, pixelRect.height >= 1, let cropped = cg.cropping(to: pixelRect) {
            square = UIImage(cgImage: cropped, scale: 1, orientation: .up)
        } else {
            square = upright
        }
        guard squareSide > 1024 else { return (square, nil) }
        let ratio = 1024 / squareSide
        let target = CGSize(width: max(floor(square.size.width * ratio), 1),
                            height: max(floor(square.size.height * ratio), 1))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        let scaled = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            square.draw(in: CGRect(origin: .zero, size: target))
        }
        return (scaled, nil)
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

    /// 默认头像渐变色板：同一昵称恒定同一组（按 Unicode 标量和取模，不用随机哈希，
    /// 避免每次启动换色）；改昵称会换一组，属于预期行为。
    static func defaultGradient(for name: String) -> [Color] {
        let palettes: [(Color, Color)] = [
            (Color(red: 0.98, green: 0.45, blue: 0.42), Color(red: 0.96, green: 0.62, blue: 0.30)), // 珊瑚 → 杏橙
            (Color(red: 0.55, green: 0.42, blue: 0.96), Color(red: 0.90, green: 0.42, blue: 0.78)), // 紫罗兰 → 粉紫
            (Color(red: 0.20, green: 0.62, blue: 0.96), Color(red: 0.25, green: 0.82, blue: 0.78)), // 天蓝 → 青
            (Color(red: 0.96, green: 0.55, blue: 0.72), Color(red: 0.98, green: 0.72, blue: 0.45)), // 樱粉 → 蜜桃
            (Color(red: 0.30, green: 0.72, blue: 0.52), Color(red: 0.55, green: 0.85, blue: 0.45)), // 翡翠 → 青柠
            (Color(red: 0.42, green: 0.48, blue: 0.96), Color(red: 0.35, green: 0.75, blue: 0.96)), // 靛蓝 → 湖蓝
        ]
        let seed = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        let pair = palettes[abs(seed) % palettes.count]
        return [pair.0, pair.1]
    }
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
                // 默认头像：按昵称取色的双色渐变底 + 白色昵称首字。
                // 不跟随强调色（旧版是强调色绿底 + 黑字，和自定义高亮一换就变脸）。
                LinearGradient(colors: Self.defaultGradient(for: name),
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .frame(width: inner, height: inner)
                    .overlay(Text(String(name.prefix(1)))
                        .font(.stv(inner * 0.4, weight: .heavy))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1))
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
                Text("暂无头像")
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
/// - 只管图片与裁剪；形状 / 头像框在「自定义外观」页选，预览按当前形状与框实时合成。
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
    private var sheetHeight: CGFloat { min(max(screenHeight * 0.72, 500), 620) }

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
        _ = cropped
        // 统一弹窗容器：标题栏固定在顶，只有中间内容滚动，卡片自带不透明表面。
        // 「无头像 / 已选图 / 裁剪中」都在同一个容器里换中间内容，不替换弹窗根视图，弹窗不会被解散。
        return AppModalContainer(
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
                    .padding(.horizontal, DS.Space.page)
                    .accessibilityIdentifier("profile.avatar.editor.preview")
                zoomRow
                    .padding(.horizontal, DS.Space.page)
                    .padding(.top, 10)
                transformRow
                    .padding(.horizontal, DS.Space.page)
                    .padding(.top, 2)
                VStack(spacing: 12) {
                    // 形状 / 头像框是外观设置，统一在「自定义外观」页选；这里只管图片与裁剪。
                    resetSection
                }
                .padding(.horizontal, DS.Space.page)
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
        .dsToast($toast, icon: "checkmark.circle.fill", bottom: DS.Metric.toastSheetBottom)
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
            ThrottledSlider(value: Binding(get: { Double(scaleBinding.wrappedValue) },
                                           set: { scaleBinding.wrappedValue = CGFloat($0) }),
                            range: Double(AvatarCropParams.minScale)...Double(AvatarCropParams.maxScale),
                            commitInterval: 0)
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

    // MARK: 恢复

    private var resetSection: some View {
        resetButton(title: "恢复默认头像", tint: STVTheme.danger) {
            DS.tick()
            // 只改弹窗内状态；点「完成」才清掉本机头像，点「取消」不会误删。
            source = nil
            pickedNewImage = false
            clearedAvatar = true
            crop = .default
            toast = "将恢复默认头像，记得点完成"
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

    /// 当前裁剪结果的实时预览（正方形裁切，已降到缩略图尺寸）。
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

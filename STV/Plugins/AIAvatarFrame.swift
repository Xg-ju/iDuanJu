import Foundation
import UIKit

/// AI 帮做头像框：复用 AI 插件工厂的用户自备 key（OpenAI 兼容接口），
/// 按当前头像形状（圆形 / 圆角方形）生成框图，再在本地确定性适配：
/// 居中裁方 → 压到 1024 → 按形状镂空中间 80%（头像区）→ 清掉形状外扩 6% 之外的四角，
/// 产出合格的透明 PNG 后走既有 setCustomFrame 上传套用（校验/落盘/自动选中全复用）。
/// 模型画得再满也不会盖住头像——镂空是本地代码做的，不靠模型自觉。
enum AIAvatarFrame {

    /// 生图模型名单独存（与插件工厂的文本模型分开），默认 gpt-image-1（支持透明底）。
    static var imageModel: String {
        get { UserDefaults.standard.string(forKey: "stv.aiFactory.imageModel") ?? "gpt-image-1" }
        set { UserDefaults.standard.set(newValue, forKey: "stv.aiFactory.imageModel") }
    }

    /// 生成并适配，返回可直接 setCustomFrame 的 PNG 数据。
    static func generate(config: AIPluginFactory.Config, style: String,
                         shape: AvatarShape) async throws -> Data {
        guard !config.apiKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw AIPluginFactory.FactoryError.badInput("先填你自己的 API key（与 AI 插件工厂共用，只存本机钥匙串）")
        }
        let raw = try await requestImage(config: config, prompt: prompt(style: style, shape: shape))
        guard let adapted = adapt(data: raw, shape: shape) else {
            throw AIPluginFactory.FactoryError.model("生成的图片读不出来，换个描述再试")
        }
        return adapted
    }

    static func prompt(style: String, shape: AvatarShape) -> String {
        let shapeText = shape == .circle
            ? "a circular ring frame for a round avatar"
            : "a rounded-square ring frame for a rounded-square avatar"
        let styleText = style.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        \(shapeText), \(styleText.isEmpty ? "elegant gold crown and sparkles" : styleText). \
        Decorations only around the outer edge ring, the center is completely empty and transparent, \
        no face, no person, no text, transparent background, square 1:1 composition, \
        the ring occupies the outer 20% border, center 80% hollow.
        """
    }

    /// OpenAI 兼容生图，AI 全套（背景/封面）共用；size 如 1024x1024 / 1024x1536。
    static func requestImage(config: AIPluginFactory.Config, prompt: String,
                             size: String = "1024x1024", transparent: Bool = true) async throws -> Data {
        let base = config.baseURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/images/generations"),
              url.scheme == "https" || url.host == "localhost" else {
            throw AIPluginFactory.FactoryError.badInput("接口地址不合法（需 https 的 OpenAI 兼容地址）")
        }
        // 先带透明底参数（gpt-image-1 支持）；接口不认参数时去掉重试，
        // 反正本地适配会镂空中心、清四角，不依赖模型给透明底。
        for transparent in (transparent ? [true, false] : [false]) {
            var body: [String: Any] = [
                "model": imageModel.trimmingCharacters(in: .whitespaces),
                "prompt": prompt, "n": 1, "size": size,
            ]
            if transparent {
                body["background"] = "transparent"
                body["output_format"] = "png"
            }
            var req = URLRequest(url: url, timeoutInterval: 180)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespaces))",
                         forHTTPHeaderField: "Authorization")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw AIPluginFactory.FactoryError.model("接口无响应")
            }
            if (200..<300).contains(http.statusCode) {
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let first = (obj["data"] as? [[String: Any]])?.first else {
                    throw AIPluginFactory.FactoryError.model("接口返回格式不是 OpenAI 兼容的 images/generations")
                }
                if let b64 = first["b64_json"] as? String, let img = Data(base64Encoded: b64) {
                    return img
                }
                if let link = first["url"] as? String, let imgURL = URL(string: link) {
                    let (img, _) = try await URLSession.shared.data(from: imgURL)
                    return img
                }
                throw AIPluginFactory.FactoryError.model("接口没返回图片数据")
            }
            if transparent, http.statusCode == 400 { continue }
            let hint = String(decoding: data.prefix(300), as: UTF8.self)
            throw AIPluginFactory.FactoryError.model("生图接口返回 HTTP \(http.statusCode)：\(hint)")
        }
        throw AIPluginFactory.FactoryError.model("生图失败")
    }

    /// 本地适配：任意生成图 → 按形状/尺寸合格的透明 PNG 框。
    /// 头像区 = 中间 80%（custom 框 overflow 10%×2），镂空与头像形状完全一致；
    /// 外圈只保留形状外扩 6% 内的装饰，与 AvatarFrameLayer 的显示裁切对齐。
    static func adapt(data: Data, shape: AvatarShape, pixel: CGFloat = 1024) -> Data? {
        guard let raw = UIImage(data: data) else { return nil }
        let upright = raw.orientedUp()
        let side = pixel
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { ctx in
            let cg = ctx.cgContext
            // 居中裁方铺满（不拉伸变形）
            let srcSide = min(upright.size.width, upright.size.height)
            let srcRect = CGRect(x: (upright.size.width - srcSide) / 2,
                                 y: (upright.size.height - srcSide) / 2,
                                 width: srcSide, height: srcSide)
            if let cropped = upright.cgImage?.cropping(to: srcRect.integral) {
                UIImage(cgImage: cropped, scale: 1, orientation: .up).draw(in: rect)
            } else {
                upright.draw(in: rect)
            }
            cg.setBlendMode(.clear)
            // 镂空头像区：中间 80% 的当前形状
            let hole = rect.insetBy(dx: side * 0.10, dy: side * 0.10)
            cg.addPath(AvatarMaskShape(kind: shape).path(in: hole).cgPath)
            cg.fillPath()
            // 清形状外扩 6% 之外（四角），与显示层裁切一致
            let outer = AvatarMaskShape(kind: shape)
                .path(in: rect.insetBy(dx: -side * 0.06, dy: -side * 0.06)).cgPath
            let outside = CGMutablePath()
            outside.addRect(rect)
            outside.addPath(outer)
            cg.addPath(outside)
            cg.fillPath(using: .evenOdd)
        }
        return image.pngData()
    }
}

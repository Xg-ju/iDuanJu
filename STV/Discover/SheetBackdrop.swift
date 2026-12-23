import SwiftUI
import UIKit

/// 给所有系统 presentation（sheet / fullScreenCover）铺同一套自定义背景。
///
/// 为什么不逐个 `.sheet` 改：
/// 1. presentation 是独立层级，根视图最底层那张背景图不会透进来，业务里几十个 sheet 逐个改容易漏；
/// 2. 背景如果写进页面内容，就会参与该页面的尺寸/位置计算 —— 这里刻意把它插成 presented 视图的
///    最底层 subview，只负责显示，不参与任何 SwiftUI 布局。
///
/// 只在「启用背景且确实有图」时工作，其余时候不动任何 view 的属性。
@MainActor
final class SheetBackdrop {
    static let shared = SheetBackdrop()

    private weak var hostWindow: UIWindow?
    private var ticker: Timer?

    private var enabled = false
    private var image: UIImage?
    private var blur: Double = 0
    private var dim: Double = 0.18
    private var dark = false

    /// 当前挂着的背景层，以及它所在 VC 原本的底色（关闭时要还回去，不能把别人的 view 永久改透明）。
    private weak var currentVC: UIViewController?
    private var originalColor: UIColor?
    private var originalOpaque = true

    // MARK: 由 SwiftUI 侧驱动

    func update(window: UIWindow?, enabled: Bool, image: UIImage?, blur: Double, dim: Double, dark: Bool) {
        self.enabled = enabled
        self.image = image
        self.blur = blur
        self.dim = dim
        self.dark = dark
        // 探针偶尔拿不到 window（0 尺寸视图在 SwiftUI 里可能不参与布局）；
        // 兜底取 key window，避免「开了背景但弹层还是老底色」这种假成功。
        if let window, hostWindow !== window {
            hostWindow = window
        } else if hostWindow == nil {
            hostWindow = Self.keyWindow()
        }
        // 1.0.47 起弹层不再需要这套「往弹层里画背景」的机制：
        // 弹窗由 `AppModalContainer` 自带不透明表面，系统 sheet 底也保持原样。
        // 这里只保留单例与探针（RootTabView 仍在用），不再定时轮询、不改任何 VC 的底色。
        _ = enabled; _ = image; _ = blur; _ = dim; _ = dark
        removeCurrent()
    }

    // MARK: 内部

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }

    private func startTicking() {
        guard ticker == nil else { return }
        // sheet 的弹出不会通知到根视图，只能低频轮询 presentation 链；0.35s 足够跟手，开销可忽略。
        let t = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    /// 系统自己的弹层（相册选择器、图片裁剪、系统 alert、分享面板、文档选择器…）。
    /// 这些一律不碰：以前会把它们的底色清成透明再塞一张背景图，结果就是
    /// 「点头像 → 拉起相册 → 相册内容消失、整屏只剩背景大图」。
    private static func isSystemContainer(_ vc: UIViewController) -> Bool {
        if vc is UIAlertController { return true }
        let name = String(describing: type(of: vc))
        let blocked = ["PHPicker", "UIImagePicker", "UIDocumentPicker", "UIActivityViewController",
                       "SFSafariViewController", "SFBrowser", "AVPlayerViewController",
                       "QLPreviewController", "_UIDocumentPicker"]
        return blocked.contains { name.contains($0) }
    }

    /// 保留为内部空实现：任何「清弹层底色 / 塞背景图」的动作都会让弹窗内容在某一瞬间只剩背景，
    /// 这正是 1.0.46 之前「点一下弹窗内容就消失」的根因，故一律不再执行。
    private func refresh() {
        removeCurrent()
    }

    private func clearUIKitBackdrops(in vc: UIViewController, depth: Int) {
        guard depth < 4 else { return }
        for child in vc.children {
            guard child is UINavigationController || child is UITabBarController else {
                clearUIKitBackdrops(in: child, depth: depth + 1)
                continue
            }
            if child.isViewLoaded {
                child.view.backgroundColor = .clear
                child.view.isOpaque = false
            }
            clearUIKitBackdrops(in: child, depth: depth + 1)
        }
    }

    private func removeCurrent() {
        if let vc = currentVC {
            vc.view.backgroundColor = originalColor
            vc.view.isOpaque = originalOpaque
        }
        currentVC = nil
        originalColor = nil
        originalOpaque = true
    }

    /// 沿 presentation 链取最顶上那个被呈现的控制器（不含 alert 之类的系统容器）。
    private func topPresented() -> UIViewController? {
        guard var vc = hostWindow?.rootViewController else { return nil }
        var depth = 0
        while let next = vc.presentedViewController, depth < 8 {
            vc = next
            depth += 1
        }
        return depth > 0 ? vc : nil
    }
}

/// 挂在根视图里，把 window、背景图与参数同步给 `SheetBackdrop`。
/// 自身不可见、不参与布局，只做一个「window 探针」。
struct SheetBackdropProbe: UIViewRepresentable {
    var enabled: Bool
    var image: UIImage?
    var blur: Double
    var dim: Double
    var dark: Bool

    func makeUIView(context: Context) -> ProbeView {
        let v = ProbeView()
        // 用 alpha 而不是 isHidden：hidden 的视图在 SwiftUI 里可能连 layout 都不跑，
        // 探针就永远等不到 window；alpha≈0 仍参与布局、不参与绘制。
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onWindow = { window in
            Task { @MainActor in
                SheetBackdrop.shared.update(
                    window: window,
                    enabled: enabled,
                    image: image,
                    blur: blur,
                    dim: dim,
                    dark: dark
                )
            }
        }
        view.sync()
    }

    final class ProbeView: UIView {
        var onWindow: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            sync()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            sync()
        }

        func sync() { onWindow?(window) }
    }
}

import SwiftUI
import UIKit

// TODO(1.0.60 合并)：D 流的 SharedRemoteImage 共享封面缓存合并后，
// 本文件整体替换为该组件（接口以 CoverImage.swift 注释为准）；
// 在此之前抖音区统一走现有 CoverStore（内存+磁盘缓存、降采样、请求合并），
// 不再用无共享缓存的 AsyncImage 现拉。图文帖的 headers（会话下发）也经这里带上。

/// 抖音区远程图：URL 归一化（`//` 补 https、空格编码）+ CoverStore 缓存，
/// 可选 fit/fill。缓存命中时首帧即显，不闪占位。
struct DouyinRemoteImage<Placeholder: View>: View {
    let rawURL: String?
    var headers: [String: String] = [:]
    var contentMode: ContentMode = .fill
    var maxPixelSize: Int = CoverPixels.poster
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var failed = false

    init(rawURL: String?, headers: [String: String] = [:],
         contentMode: ContentMode = .fill, maxPixelSize: Int = CoverPixels.poster,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.rawURL = rawURL
        self.headers = headers
        self.contentMode = contentMode
        self.maxPixelSize = maxPixelSize
        self.placeholder = placeholder
        if let normalized = Self.normalize(rawURL) {
            _image = State(initialValue:
                CoverStore.shared.cachedImage(url: normalized, maxPixelSize: maxPixelSize)
                ?? CoverStore.shared.cachedVariant(url: normalized))
        }
    }

    /// 与全站一致走 CoverURL 归一化（//、&amp;、空格/中文、data: 等）。
    static func normalize(_ raw: String?) -> String? { CoverURL.normalize(raw) }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: "\(Self.normalize(rawURL) ?? "")|\(maxPixelSize)") { await load() }
    }

    private func load() async {
        guard let url = Self.normalize(rawURL) else { failed = true; return }
        if let hit = CoverStore.shared.cachedImage(url: url, maxPixelSize: maxPixelSize) {
            if image !== hit { image = hit }
            return
        }
        // 有限次退避重试（共 3 轮，0.6s/1.8s），与全站 CoverImage 一致；
        // 失败后保留调用方占位（不空白由各调用方占位保证，表情/背景图为有意透明）。
        for round in 0..<3 {
            if round > 0 {
                do { try await Task.sleep(nanoseconds: round == 1 ? 600_000_000 : 1_800_000_000) }
                catch { return }
            }
            do {
                let loaded = try await CoverStore.shared.image(
                    url: url, headers: headers, maxPixelSize: maxPixelSize)
                guard !Task.isCancelled else { return }
                image = loaded
                failed = false
                return
            } catch {
                if Task.isCancelled { return }
                if !CoverURL.isRetryable(error) { break }
            }
        }
        if image == nil { failed = true }
    }
}

/// 全屏流手势层（UIKit）：单击立即响应（不等双击判读），双击点赞时由
/// 调用方纠正单击先行的暂停切换；长按带移动阈值，滑动即取消倍速。
/// 单击需等长按失败（抬手即失败，不增加体感延迟），但不等双击。
struct DouyinTapLayer: UIViewRepresentable {
    var onSingleTap: () -> Void
    var onDoubleTap: () -> Void
    var onHoldChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator

        let doubleTap = UITapGestureRecognizer(
            target: coordinator, action: #selector(Coordinator.handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2

        let longPress = UILongPressGestureRecognizer(
            target: coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.allowableMovement = 12 // 移动超阈值取消，不与竖滑分页抢
        longPress.delegate = coordinator

        let singleTap = UITapGestureRecognizer(
            target: coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: longPress) // 长按成立时不误触暂停；不等双击

        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(singleTap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: DouyinTapLayer
        init(_ parent: DouyinTapLayer) { self.parent = parent }

        @objc func handleSingleTap() { parent.onSingleTap() }
        @objc func handleDoubleTap() { parent.onDoubleTap() }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                parent.onHoldChanged(true)
            case .ended, .cancelled, .failed:
                parent.onHoldChanged(false)
            default:
                break
            }
        }

        // 长按与竖滑分页可同时识别：分页一动，长按靠 allowableMovement 自行失败。
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

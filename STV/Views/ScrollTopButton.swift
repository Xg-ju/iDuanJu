import SwiftUI
import UIKit

/// 右下角「返回顶部」悬浮按钮：只在「外观与主题 → 返回顶部按钮」开启、
/// 且列表下滑超过一屏的 60%（至少 360pt）时出现；回到顶部附近自动隐藏。
struct ScrollTopButtonModifier: ViewModifier {
    @ObservedObject private var theme = AppThemeStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutMetrics) private var layout

    @State private var scrollView: UIScrollView?
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomTrailing) {
                if theme.showScrollTopButton && visible {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        guard let sv = scrollView else { return }
                        let top = CGPoint(x: 0, y: -sv.adjustedContentInset.top)
                        if reduceMotion {
                            sv.setContentOffset(top, animated: false)
                        } else {
                            sv.setContentOffset(top, animated: true)
                        }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(STVTheme.accentPrimary)
                            .frame(width: 44, height: 44)
                            .background { GlassGround() }
                            .overlay(Circle().stroke(STVTheme.cardBorder, lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressScale(scale: 0.94))
                    .padding(.trailing, 18)
                    // 避让底部主导航胶囊。
                    .padding(.bottom, layout.tier == .compact ? 96 : 88)
                    .transition(.opacity.combined(with: .scale(scale: 0.86)))
                    .accessibilityLabel("返回顶部")
                    .accessibilityIdentifier("scrollToTop")
                }
            }
            .background(ScrollTopProbe(scrollView: $scrollView, visible: $visible))
            .animation(reduceMotion ? nil : DS.motion(.easeOut(duration: 0.22), reduce: false), value: visible)
    }

    private struct GlassGround: View {
        var body: some View {
            ZStack {
                Circle().fill(.ultraThinMaterial)
                Circle().fill(STVTheme.surface.opacity(0.72))
            }
        }
    }
}

extension View {
    /// 给任意页面 ScrollView 挂上「返回顶部」悬浮按钮（开关在 外观与主题 里）。
    func scrollTopButton() -> some View { modifier(ScrollTopButtonModifier()) }
}

/// 监听所在 ScrollView 的偏移，超过阈值就把 `visible` 置真。
private struct ScrollTopProbe: UIViewRepresentable {
    @Binding var scrollView: UIScrollView?
    @Binding var visible: Bool

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
        view.onChange = { sv, offset in
            DispatchQueue.main.async {
                if scrollView !== sv { scrollView = sv }
                let threshold = max(360, sv.bounds.height * 0.6)
                let shouldShow = offset > threshold
                if visible != shouldShow { visible = shouldShow }
            }
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.attach()
    }

    final class ProbeView: UIView {
        var onChange: ((UIScrollView, CGFloat) -> Void)?
        private weak var observed: UIScrollView?
        private var observation: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        func attach() {
            guard window != nil else { return }
            guard let sv = findScrollView() else { return }
            guard observed !== sv else { return }
            observed = sv
            observation = sv.observe(\.contentOffset, options: [.new]) { [weak self] view, _ in
                self?.onChange?(view, view.contentOffset.y + view.adjustedContentInset.top)
            }
            onChange?(sv, sv.contentOffset.y + sv.adjustedContentInset.top)
        }

        private func findScrollView() -> UIScrollView? {
            var view: UIView? = superview
            while let current = view {
                if let sv = current as? UIScrollView { return sv }
                view = current.superview
            }
            return nil
        }
    }
}

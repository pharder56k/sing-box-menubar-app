import AppKit
import SwiftUI

/// Forces the enclosing `NSScrollView` (e.g. backing a SwiftUI `ScrollView`) to always use
/// macOS native `.overlay` floating scrollbars with zero layout gutter, even when an external
/// mouse is connected or System Settings has "Show scroll bars: Always" enabled.
struct OverlayScrollbarConfigurator: NSViewRepresentable {
    let isDark: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isDark: isDark)
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.coordinator = context.coordinator
        context.coordinator.update(isDark: isDark, from: view)
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.coordinator = context.coordinator
        context.coordinator.update(isDark: isDark, from: nsView)
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
        nsView.coordinator = nil
        coordinator.teardown()
    }

    final class AnchorView: NSView {
        weak var coordinator: Coordinator?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            coordinator?.attachAndApply(from: self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.attachAndApply(from: self)
        }

        override func layout() {
            super.layout()
            coordinator?.attachAndApply(from: self)
        }
    }

    @MainActor
    final class Coordinator {
        private var isDark: Bool
        private weak var observedScrollView: NSScrollView?
        private nonisolated(unsafe) var scrollerStyleObservation: NSKeyValueObservation?
        private nonisolated(unsafe) var preferredStyleObserver: NSObjectProtocol?
        private var isApplying = false

        init(isDark: Bool) {
            self.isDark = isDark
            self.preferredStyleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reapplyToObservedScrollView()
                }
            }
        }

        deinit {
            scrollerStyleObservation?.invalidate()
            if let observer = preferredStyleObserver {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func teardown() {
            scrollerStyleObservation?.invalidate()
            scrollerStyleObservation = nil
            if let observer = preferredStyleObserver {
                NotificationCenter.default.removeObserver(observer)
                preferredStyleObserver = nil
            }
            observedScrollView = nil
        }

        func update(isDark: Bool, from anchorView: NSView) {
            self.isDark = isDark
            attachAndApply(from: anchorView)
            DispatchQueue.main.async { [weak self, weak anchorView] in
                guard let self, let anchorView else { return }
                self.attachAndApply(from: anchorView)
            }
        }

        func attachAndApply(from anchorView: NSView) {
            guard let scrollView = Self.findEnclosingScrollView(from: anchorView) else {
                return
            }

            if observedScrollView !== scrollView {
                scrollerStyleObservation?.invalidate()
                observedScrollView = scrollView
                scrollerStyleObservation = scrollView.observe(\.scrollerStyle, options: [.new]) { [weak self] sv, _ in
                    if Thread.isMainThread {
                        MainActor.assumeIsolated {
                            if sv.scrollerStyle != .overlay {
                                self?.applyOverlayStyle(to: sv)
                            }
                        }
                    } else {
                        Task { @MainActor [weak self, weak sv] in
                            guard let self, let sv else { return }
                            if sv.scrollerStyle != .overlay {
                                self.applyOverlayStyle(to: sv)
                            }
                        }
                    }
                }
            }

            applyOverlayStyle(to: scrollView)
        }

        private func reapplyToObservedScrollView() {
            guard let scrollView = observedScrollView else { return }
            applyOverlayStyle(to: scrollView)
        }

        private func applyOverlayStyle(to scrollView: NSScrollView) {
            guard !isApplying else { return }
            isApplying = true
            defer { isApplying = false }

            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
            if !scrollView.autohidesScrollers {
                scrollView.autohidesScrollers = true
            }
            if scrollView.drawsBackground {
                scrollView.drawsBackground = false
            }
            if let vScroller = scrollView.verticalScroller, vScroller.scrollerStyle != .overlay {
                vScroller.scrollerStyle = .overlay
            }
            if let hScroller = scrollView.horizontalScroller, hScroller.scrollerStyle != .overlay {
                hScroller.scrollerStyle = .overlay
            }
            let targetKnobStyle: NSScroller.KnobStyle = isDark ? .light : .dark
            if scrollView.scrollerKnobStyle != targetKnobStyle {
                scrollView.scrollerKnobStyle = targetKnobStyle
            }
        }

        private static func findEnclosingScrollView(from view: NSView) -> NSScrollView? {
            if let direct = view.enclosingScrollView {
                return direct
            }
            var current: NSView? = view.superview
            while let candidate = current {
                if let scrollView = candidate as? NSScrollView {
                    return scrollView
                }
                current = candidate.superview
            }
            return nil
        }
    }
}

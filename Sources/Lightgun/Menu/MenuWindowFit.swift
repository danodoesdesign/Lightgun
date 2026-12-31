import AppKit
import SwiftUI

/// MenuBarExtra can keep its tallest frame after a disclosure closes, even
/// though SwiftUI has already shrunk the content. Fit only this window to
/// BarKit's measured viewport, leaving its top edge under the status item.
struct MenuWindowFit: NSViewRepresentable {
    final class Measure: NSView {
        private var pending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            fitAfterLayout()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            fitAfterLayout()
        }

        private func fitAfterLayout() {
            guard !pending, window != nil else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pending = false
                guard let window, bounds.height > 0, abs(window.frame.width - bounds.width) < 1 else { return }
                let height = bounds.height.rounded(.up)
                var frame = window.frame
                guard frame.height > height else { return }
                frame.origin.y = frame.maxY - height
                frame.size.height = height
                window.setFrame(frame, display: true)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Measure { Measure() }
    func updateNSView(_ view: Measure, context: Context) {}
}

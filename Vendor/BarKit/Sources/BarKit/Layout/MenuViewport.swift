import AppKit
import SwiftUI

/// A window-style status item can outgrow the display when several sections
/// are open. Keep a single copy of its content so scrolling never resets a
/// disclosure, a recorder or an active device view.
public struct MenuViewport<Content: View>: View {
    private let limit: CGFloat?
    private let content: Content
    @State private var measured: CGFloat?

    public init(maxHeight: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        limit = maxHeight
        self.content = content()
    }

    public var body: some View {
        let available = limit ?? max(1, (NSScreen.main?.visibleFrame.height ?? 800) - 36)
        ScrollView {
            content
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height > 0 { measured = height.rounded(.up) }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: MenuTheme.Metrics.width, height: min(available, measured ?? available))
    }
}

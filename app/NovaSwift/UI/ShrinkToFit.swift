import SwiftUI

/// `NovaDialog` and `DialogChrome` have no viewport cap; this only scales down. `scaleEffect` doesn't feed back into measurement.
private struct ShrinkToFitViewport: ViewModifier {
    var margin: CGFloat = 16
    @State private var contentSize: CGSize = .zero

    func body(content: Content) -> some View {
        GeometryReader { geo in
            // A parent may force it wider than the device, so cap to the screen less safe-area insets.
            let insets = geo.safeAreaInsets
            let boundW = min(geo.size.width, Self.screenSize.width)
            let boundH = min(geo.size.height, Self.screenSize.height)
            let availW = max(1, boundW - insets.leading - insets.trailing - margin * 2)
            let availH = max(1, boundH - insets.top - insets.bottom - margin * 2)
            let scale: CGFloat = (contentSize.width > 0 && contentSize.height > 0)
                ? min(1, min(availW / contentSize.width, availH / contentSize.height))
                : 1
            content
                .background(GeometryReader { inner in
                    Color.clear.preference(key: DialogSizeKey.self, value: inner.size)
                })
                .cursorScaleEffect(scale)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .onPreferenceChange(DialogSizeKey.self) { contentSize = $0 }
    }

    private static var screenSize: CGSize {
        #if os(iOS)
        return UIScreen.main.bounds.size
        #else
        return CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        #endif
    }
}

private struct DialogSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

extension View {
    func shrinkToFitViewport(margin: CGFloat = 16) -> some View {
        modifier(ShrinkToFitViewport(margin: margin))
    }
}

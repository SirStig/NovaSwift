import SwiftUI
import NovaSwiftKit
#if os(macOS)
import AppKit
#endif

struct GridPagingModifier: ViewModifier {
    let currentPage: Int
    let pageCount: Int
    let onChange: (Int) -> Void
    var keyboard: GridKeyboardSelection? = nil

    @State private var padAccumulated: CGFloat = 0
    private static let padPointsPerRow: CGFloat = 80

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            // The d-pad's 80 pt nudge is exactly one row.
            .background(ScrollWheelCatcher { rows in step(rows) })
            #endif
            #if !os(tvOS)
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onEnded { value in
                        if value.translation.height < -40 { step(1) }
                        else if value.translation.height > 40 { step(-1) }
                    }
            )
            #endif
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { arrow(.up); return .handled }
            .onKeyPress(.downArrow) { arrow(.down); return .handled }
            .onKeyPress(.leftArrow) { arrow(.left); return keyboard == nil ? .ignored : .handled }
            .onKeyPress(.rightArrow) { arrow(.right); return keyboard == nil ? .ignored : .handled }
            .onKeyPress(.space) {
                guard let keyboard else { return .ignored }
                keyboard.onSpace()
                return .handled
            }
            // Suppresses the macOS focus ring, which lingers past the panel during dismiss.
            .cursorPannable { delta in
                padAccumulated += delta.dy
                var rows = 0
                while padAccumulated >= Self.padPointsPerRow { rows += 1; padAccumulated -= Self.padPointsPerRow }
                while padAccumulated <= -Self.padPointsPerRow { rows -= 1; padAccumulated += Self.padPointsPerRow }
                if rows != 0 { step(rows) }
                // Right stick and d-pad past the edge page; the left stick moves the cursor.
                if (rows > 0 && currentPage >= pageCount - 1) || (rows < 0 && currentPage <= 0) {
                    padAccumulated = 0
                }
            }
    }

    private func arrow(_ key: GridKeyboardNav.Key) {
        guard let keyboard else {
            if key == .up { step(-1) } else if key == .down { step(1) }
            return
        }
        let offset = currentPage * GridKeyboardNav.columns
        let slot = keyboard.selectedIndex.map { i -> Int in
            let s = i - offset
            return (0..<GridKeyboardNav.visibleSlots).contains(s) ? s : -1
        } ?? -1
        let r = GridKeyboardNav.step(slot: slot, offset: offset, count: keyboard.count, key: key)
        let page = r.offset / GridKeyboardNav.columns
        if page != currentPage { onChange(page) }
        if r.offset + r.slot < keyboard.count { keyboard.onSelect(r.offset + r.slot) }
    }

    private func step(_ delta: Int) {
        let next = min(max(currentPage + delta, 0), pageCount - 1)
        if next != currentPage { onChange(next) }
    }

}

struct GridKeyboardSelection {
    var selectedIndex: Int?
    var count: Int
    var onSelect: (Int) -> Void
    var onSpace: () -> Void
}

extension View {
    func gridPaging(currentPage: Int, pageCount: Int, keyboard: GridKeyboardSelection? = nil,
                    onChange: @escaping (Int) -> Void) -> some View {
        modifier(GridPagingModifier(currentPage: currentPage, pageCount: pageCount,
                                    onChange: onChange, keyboard: keyboard))
    }
}

#if os(macOS)
private struct ScrollWheelCatcher: NSViewRepresentable {
    /// Only hit-tests for scroll-wheel events (read from `NSApp`'s current event), so taps pass through.
    let onStep: (Int) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onStep = onStep
        return view
    }
    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.onStep = onStep
    }

    final class CatcherView: NSView {
        var onStep: ((Int) -> Void)?

        private var accumulated: CGFloat = 0
        private let pointsPerRow: CGFloat = 24

        override func scrollWheel(with event: NSEvent) {
            guard event.momentumPhase == [] else { return }

            if event.hasPreciseScrollingDeltas {
                accumulated += event.scrollingDeltaY
                var rows = 0
                while accumulated <= -pointsPerRow { rows += 1; accumulated += pointsPerRow }
                while accumulated >= pointsPerRow { rows -= 1; accumulated -= pointsPerRow }
                if rows != 0 { onStep?(rows) }
                // Ignore trackpad momentum, or the grid keeps paging after the fingers lift.
                if event.phase == .ended || event.phase == .cancelled { accumulated = 0 }
            } else {
                if event.scrollingDeltaY < 0 { onStep?(1) }
                else if event.scrollingDeltaY > 0 { onStep?(-1) }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .scrollWheel ? self : nil
        }
    }
}
#endif

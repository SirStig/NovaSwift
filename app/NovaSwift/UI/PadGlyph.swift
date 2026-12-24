import SwiftUI
import GameController

@MainActor
final class PadState: ObservableObject {
    static let shared = PadState()

    @Published private(set) var pad: GCExtendedGamepad?
    @Published private(set) var vendorName: String?

    var isConnected: Bool { pad != nil }

    private init() {
        for name in GCController.activeChangeNotifications {
            NotificationCenter.default.addObserver(forName: name, object: nil,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    private func refresh() {
        let active = GCController.active
        pad = active?.extendedGamepad
        vendorName = active?.vendorName
    }

    func hintLabel(for action: GameAction, bindings: PadBindings) -> String? {
        guard let pad else { return nil }
        guard let button = bindings.button(for: action) else { return nil }
        return button.displayName(on: pad)
    }
}

struct PadGlyph: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var padState = PadState.shared
    let action: GameAction
    var size: CGFloat = 16
    var tint: Color = novaAmber

    init(_ action: GameAction, size: CGFloat = 16, tint: Color = novaAmber) {
        self.action = action
        self.size = size
        self.tint = tint
    }

    var body: some View {
        if let pad = padState.pad, let button = model.padBindings.button(for: action) {
            if let symbol = button.symbolName(on: pad) {
                Image(systemName: symbol)
                    .font(.system(size: size, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
            } else {
                Text(button.displayName(on: pad))
                    .font(.system(size: size * 0.75, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }
}

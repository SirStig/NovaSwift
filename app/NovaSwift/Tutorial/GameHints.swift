import SwiftUI
import NovaSwiftStory

typealias GameHint = NovaHint

/// Once per install, not per pilot.
enum HintTracker {
    private static func key(_ id: String) -> String { NovaHints.storageKey(id) }

    static func seen(_ id: String) -> Bool { UserDefaults.standard.bool(forKey: key(id)) }
    static func markSeen(_ id: String) { UserDefaults.standard.set(true, forKey: key(id)) }

    static func resetAll() {
        for hint in GameHints.all { UserDefaults.standard.removeObject(forKey: key(hint.id)) }
    }
}

/// Shared with the Godot frontend as `NovaHints`.
enum GameHints {
    static let spaceportServices = NovaHints.spaceportServices
    static let missionBBS = NovaHints.missionBBS
    static let outfitter = NovaHints.outfitter
    static let all: [GameHint] = NovaHints.all
}

struct HintBanner: View {
    let hint: GameHint
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: hint.systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(novaAmber)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(hint.title)
                    .novaFont(.body, weight: .bold).foregroundStyle(novaAmber)
                Text(hint.message)
                    .novaFont(.caption).foregroundStyle(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.novaPlain)
        }
        .padding(14)
        .frame(maxWidth: 460, alignment: .leading)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(novaAmber.opacity(0.4)))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
    }
}

extension View {
    /// `active` must already include the "Tutorial hints" setting.
    func gameHint(_ hint: GameHint, active: Bool,
                  dismissed: Binding<Bool>) -> some View {
        overlay(alignment: .top) {
            if NovaHints.shouldShow(active: active, dismissed: dismissed.wrappedValue,
                                    seen: HintTracker.seen(hint.id)) {
                HintBanner(hint: hint) {
                    HintTracker.markSeen(hint.id)
                    dismissed.wrappedValue = true
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(50)
            }
        }
    }
}

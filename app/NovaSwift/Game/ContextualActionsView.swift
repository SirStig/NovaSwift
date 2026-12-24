import SwiftUI

/// On macOS/tvOS a text hint; on iOS tappable pills, priority Land > Board > Hail > Jump > Escorts, max three.
/// Reshaping is debounced so the row can't strobe under a thumb.
struct ContextualActionsView: View {
    @ObservedObject var hud: GameHUDModel
    var landOnly = false
    var onAction: (GameAction) -> Void = { _ in }
    var rightInset: CGFloat = 0
    var clusterInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0)
    /// Devices with no home-indicator inset need the strip lifted above the message line.
    var bottomSafeInset: CGFloat = 0

    private enum ContextualAction: Equatable, Identifiable {
        case land(String)     // cleared to set down on the named stellar
        case board(String)    // locked target is a disabled hulk
        case hail(String)     // a ship (or selected planet) to contact
        case jump(String)     // course plotted and clear to engage
        case escorts          // under attack with a wing to command

        var id: String {
            switch self {
            case .land: return "land"
            case .board: return "board"
            case .hail: return "hail"
            case .jump: return "jump"
            case .escorts: return "escorts"
            }
        }
    }

    @State private var shown: [ContextualAction] = []
    @State private var escortOrdersOpen = false

    private var desired: [ContextualAction] {
        var pills: [ContextualAction] = []
        if hud.landReady, !hud.landName.isEmpty { pills.append(.land(hud.landName)) }
        guard !landOnly else { return pills }
        if !hud.targetName.isEmpty, hud.targetDisabled { pills.append(.board(hud.targetName)) }
        if !hud.targetName.isEmpty {
            pills.append(.hail(hud.targetName))
        } else if !hud.navTargetName.isEmpty {
            pills.append(.hail(hud.navTargetName))
        }
        if !hud.navCourseSystemName.isEmpty, hud.canJumpNow { pills.append(.jump(hud.navCourseSystemName)) }
        if hud.underAttack, hud.hasEscorts { pills.append(.escorts) }
        return Array(pills.prefix(3))
    }

    private var bottomPadding: CGFloat {
        #if os(iOS)
        max(6, MessageLogView.mobileBand + 4 - bottomSafeInset)
        #else
        8
        #endif
    }

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                content
                Spacer(minLength: 0)
            }
            #if os(iOS)
            .padding(.horizontal, max(clusterInsets.leading, clusterInsets.trailing) + 8)
            #endif
            .padding(.trailing, rightInset)
            .padding(.bottom, bottomPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .novaResponsive()
        .animation(.easeInOut(duration: 0.15), value: hud.landPrompt)
        #if os(iOS)
        .task(id: desired) {
            // Debounced: a new pill shows fast, a departing one lingers so it can't vanish from under a thumb.
            let target = desired
            guard target != shown else { return }
            let removes = shown.contains { !target.contains($0) }
            try? await Task.sleep(nanoseconds: removes ? 450_000_000 : 90_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.15)) {
                shown = target
                if !target.contains(.escorts) { escortOrdersOpen = false }
            }
        }
        #endif
    }

    @ViewBuilder private var content: some View {
        #if os(iOS)
        VStack(spacing: 7) {
            // Undebounced so "slow down" tracks reality.
            if !hud.landName.isEmpty, !hud.landReady, !hud.landPrompt.isEmpty {
                hint(hud.landPrompt).allowsHitTesting(false)
            }
            if escortOrdersOpen {
                ViewThatFits(in: .horizontal) {
                    escortOrdersRow(.full)
                    escortOrdersRow(.iconOnly)
                }
            } else if !shown.isEmpty {
                ViewThatFits(in: .horizontal) {
                    pillRow(.full)
                    pillRow(.short)
                    pillRow(.iconOnly)
                }
            }
        }
        #else
        // The original has one status line (0x0087550b) and no land hint; keep the two from overlapping.
        if !hud.landPrompt.isEmpty {
            hint(hud.landPrompt).allowsHitTesting(false)
                .padding(.bottom, hud.message == nil ? 0 : MessageLogView.lineHeight)
                .animation(.easeInOut(duration: 0.15), value: hud.message == nil)
        }
        #endif
    }


    private enum PillStyle { case full, short, iconOnly }

    private func pillRow(_ style: PillStyle) -> some View {
        HStack(spacing: 8) {
            ForEach(shown) { pill(for: $0, style) }
        }
        .fixedSize()
    }

    @ViewBuilder private func pill(for action: ContextualAction, _ style: PillStyle) -> some View {
        switch action {
        case .land(let name):
            landPill(name, style)
        case .board:
            actionPill(icon: "shippingbox.fill", label: "Board", style) { onAction(.board) }
        case .hail:
            actionPill(icon: "antenna.radiowaves.left.and.right", label: "Hail", style) { onAction(.hailTarget) }
        case .jump(let system):
            actionPill(icon: "bolt.horizontal.circle.fill",
                       label: style == .full ? "Jump: \(system)" : "Jump", style) { onAction(.hyperjump) }
        case .escorts:
            actionPill(icon: "person.3.fill", label: "Escorts", style) {
                withAnimation(.easeOut(duration: 0.15)) { escortOrdersOpen = true }
            }
        }
    }

    private func landPill(_ name: String, _ style: PillStyle) -> some View {
        ContextPillButton(action: { onAction(.land) }, accessibility: "Land on \(name)") {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.to.line")
                if style != .iconOnly {
                    Text(style == .full ? "Land on \(name)" : "Land").lineLimit(1)
                }
                PadGlyph(.land, size: 13, tint: .black)
            }
            .novaFont(.hud, weight: .semibold, size: 13)
            .foregroundStyle(.black)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .frame(minWidth: 44, minHeight: 36)
            .background(Capsule().fill(novaAmber))
            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
        }
        .transition(.opacity)
    }

    private func actionPill(icon: String, label: String, _ style: PillStyle,
                            action: @escaping () -> Void) -> some View {
        ContextPillButton(action: action, accessibility: label) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                if style != .iconOnly { Text(label).lineLimit(1) }
            }
            .novaFont(.hud, weight: .semibold, size: 13)
            .foregroundStyle(novaAmber)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .frame(minWidth: 44, minHeight: 36)
            .background(Capsule().fill(Color.black.opacity(0.6)))
            .overlay(Capsule().strokeBorder(novaAmber.opacity(0.4)))
            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
        }
        .transition(.opacity)
    }

    private func escortOrdersRow(_ style: PillStyle) -> some View {
        HStack(spacing: 8) {
            actionPill(icon: "flame.fill", label: "Aggressive", style) { issueEscortOrder(.commandEscortAggressive) }
            actionPill(icon: "shield.fill", label: "Defensive", style) { issueEscortOrder(.commandEscortDefensive) }
            actionPill(icon: "wind", label: "Evasive", style) { issueEscortOrder(.commandEscortEvasive) }
            actionPill(icon: "pause.fill", label: "Hold", style) { issueEscortOrder(.commandEscortHold) }
            ContextPillButton(action: {
                withAnimation(.easeOut(duration: 0.15)) { escortOrdersOpen = false }
            }, accessibility: "Close") {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.black.opacity(0.6)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25)))
            }
            .transition(.opacity)
        }
        .fixedSize()
    }

    private func issueEscortOrder(_ order: GameAction) {
        onAction(order)
        withAnimation(.easeOut(duration: 0.15)) { escortOrdersOpen = false }
    }


    private func hint(_ text: String) -> some View {
        Text(text)
            #if os(iOS)
            .novaFont(.hud, weight: .semibold, size: 12)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            #else
            .novaFont(.hud, weight: .semibold)
            #endif
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
            .transition(.opacity)
    }
}

/// iOS uses the UIKit `PressCatcher`: a SwiftUI `Button` over SKView competes for the touch and loses taps.
private struct ContextPillButton<Label: View>: View {
    let action: () -> Void
    var accessibility: String = ""
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        #if os(iOS)
        label()
            .opacity(pressed ? 0.7 : 1)
            .scaleEffect(pressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.08), value: pressed)
            .padding(5)
            .contentShape(Rectangle())
            .overlay(PressCatcher(onPressChange: { pressed = $0 }, onTap: action))
            .padding(-5)
            .cursorClickable(action)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
        #else
        Button(action: action, label: label).buttonStyle(.novaPlain)
        #endif
    }
}

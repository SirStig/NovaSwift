import SwiftUI
import NovaSwiftKit

/// DITL #1008 "Negotiation", frame PICT #8514 (262×107). Item 2 is the message, items 1/0 the buttons.
struct NegotiationView: View {
    let graphics: SpaceportGraphics?
    let message: String
    let primaryLabel: String
    var primaryEnabled: Bool = true
    let secondaryLabel: String
    var secondaryEnabled: Bool = true
    var onPrimary: () -> Void
    var onSecondary: () -> Void
    /// The DLOG has no close box, so tap-outside is the only non-button dismissal.
    var onDismiss: () -> Void

    private static let framePictID = 8514

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            if let graphics, let frame = graphics.pict(Self.framePictID) {
                let d = DITLPlacement(graphics.game, 1008, frame: frame)
                NovaMenu(frame: frame, overlay: true) { space in
                    let msg = d.rect(2, top: 6, left: 7, bottom: 31, right: 255)
                    NovaText(message, size: 11, width: msg.width)
                        .frame(height: msg.height, alignment: .leading)
                        .ditlPlace(space, d, msg)
                    let top = d.rect(1, top: 39, left: 58, bottom: 65, right: 204)
                    NovaButton(graphics: graphics, title: primaryLabel, ditl: top, enabled: primaryEnabled, action: onPrimary)
                        .ditlPlace(space, d, top)
                    let bottom = d.rect(0, top: 74, left: 58, bottom: 100, right: 204)
                    NovaButton(graphics: graphics, title: secondaryLabel, ditl: bottom, enabled: secondaryEnabled, action: onSecondary)
                        .ditlPlace(space, d, bottom)
                }
            } else {
                fallbackPanel
            }
        }
        .novaResponsive()
        .cursorCancel(onDismiss)
        .cursorModal()
    }

    // MARK: Fallback (no loaded PICT/button art — demo/no-data path)

    private var fallbackPanel: some View {
        VStack(spacing: 14) {
            Text(message).novaFont(.body).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            fallbackButton(primaryLabel, enabled: primaryEnabled, action: onPrimary)
            fallbackButton(secondaryLabel, enabled: secondaryEnabled, action: onSecondary)
        }
        .padding(20)
        .frame(maxWidth: 320)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(novaAmber.opacity(0.35)))
    }

    private func fallbackButton(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).novaFont(.button).foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 25)
                .background(Color(white: 0.25), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.novaPlain)
        .disabled(!enabled)
    }
}


#Preview("Bribe a hostile") {
    NegotiationView(
        graphics: nil,
        message: "Pay us 2,500 credits and we'll let you go.",
        primaryLabel: "Offer Bribe", primaryEnabled: true,
        secondaryLabel: "Beg For Mercy", secondaryEnabled: true,
        onPrimary: {}, onSecondary: {}, onDismiss: {})
    .frame(width: 900, height: 650)
    .preferredColorScheme(.dark)
}

#Preview("Mission pay haggle") {
    NegotiationView(
        graphics: nil,
        message: "500 credits is our final offer for this run.",
        primaryLabel: "Demand More", primaryEnabled: true,
        secondaryLabel: "Accept Price", secondaryEnabled: true,
        onPrimary: {}, onSecondary: {}, onDismiss: {})
    .frame(width: 900, height: 650)
    .preferredColorScheme(.dark)
}

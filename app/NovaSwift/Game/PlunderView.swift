import SwiftUI
import NovaSwiftKit

struct PlunderLine: Identifiable {
    let id = UUID()
    let label: String
    let amount: String
}

/// DITL #1011, PICT #8515 (309×198). Cargo/Credits/Ammo slot order is a guess; item 0 is Abort.
struct PlunderView: View {
    let graphics: SpaceportGraphics?
    let targetName: String
    let cargoLines: [PlunderLine]
    let creditsAboard: Int
    let ammoAboard: Int
    let energyAboard: Int
    /// nil = can't be captured.
    let captureChance: Int?

    var onTakeCargo: () -> Void
    var onTakeCredits: () -> Void
    var onTakeAmmo: () -> Void
    var onTakeEnergy: () -> Void
    var onCaptureShip: () -> Void
    /// snd 153 (0x00482940).
    var onRefused: () -> Void = {}
    var onDismiss: () -> Void

    private static let framePictID = 8515

    private var hasCargo: Bool { cargoLines.contains { $0.amount != "0" } }
    private var totalCargoTons: Int { cargoLines.compactMap { Int($0.amount) }.reduce(0, +) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            if let graphics, let frame = graphics.pict(Self.framePictID) {
                let d = DITLPlacement(graphics.game, 1011, frame: frame)
                NovaMenu(frame: frame, overlay: true) { space in
                    let panel = d.rect(4, top: 7, left: 11, bottom: 103, right: 298)
                    manifest(panel.size).ditlPlace(space, d, panel)
                    ditlButton(graphics, space, d, d.rect(5, top: 110, left: 16, bottom: 135, right: 105),
                               "Energy", enabled: energyAboard > 0, action: onTakeEnergy)
                    ditlButton(graphics, space, d, d.rect(1, top: 110, left: 110, bottom: 135, right: 199),
                               "Cargo", enabled: hasCargo, action: onTakeCargo)
                    ditlButton(graphics, space, d, d.rect(3, top: 110, left: 204, bottom: 135, right: 293),
                               "Credits", enabled: creditsAboard > 0, action: onTakeCredits)
                    ditlButton(graphics, space, d, d.rect(2, top: 138, left: 35, bottom: 163, right: 124),
                               "Ammo", enabled: ammoAboard > 0, action: onTakeAmmo)
                    ditlButton(graphics, space, d, d.rect(6, top: 138, left: 129, bottom: 163, right: 275),
                               "Capture Ship", enabled: captureChance != nil, action: onCaptureShip)
                    ditlButton(graphics, space, d, d.rect(0, top: 166, left: 91, bottom: 191, right: 217),
                               "Abort", enabled: true, action: onDismiss)
                }
            } else {
                fallbackPanel
            }
        }
        .novaResponsive()
        .cursorCancel(onDismiss)
        .cursorModal()
    }

    /// Three-slice caps are 13 px.
    private func ditlButton(_ graphics: SpaceportGraphics, _ space: NovaSpace, _ d: DITLPlacement,
                            _ rect: CGRect, _ title: String,
                            enabled: Bool, action: @escaping () -> Void) -> some View {
        NovaButton(graphics: graphics, title: title, width: max(0, rect.width - 26),
                   enabled: enabled, onRefused: onRefused, action: action)
            .ditlPlace(space, d, rect)
    }

    /// Labels from STR# 2002. The original has no "Credits:" or "Energy:" label.
    private func manifest(_ size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            NovaText("Select what to plunder from this ship:", size: 11, color: novaAmber, weight: .bold)
            manifestRow("Cargo:", hasCargo ? "\(totalCargoTons) tons" : "None")
            manifestRow("Ammo:", ammoAboard > 0 ? "\(ammoAboard)" : "None")
            if let captureChance {
                manifestRow("Capture Odds:", "\(captureChance)%")
            }
            Divider().overlay(Color(white: 0.3))
            NovaText("\(creditsAboard) credits · \(energyAboard) energy",
                     size: 10, color: Color(white: 0.65))
        }
        .padding(6)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Color.black.opacity(0.55))
        .clipped()
    }

    private func manifestRow(_ label: String, _ value: String) -> some View {
        HStack {
            NovaText(label, size: 11, width: 100)
            NovaText(value, size: 11, width: 100, align: .trailing)
        }
    }

    // MARK: Fallback (no loaded PICT/button art — demo/no-data path)

    private var fallbackPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Select what to plunder from this ship:").novaFont(.heading, weight: .bold).foregroundStyle(novaAmber)
            HStack { Text("Cargo:").novaFont(.body).foregroundStyle(.white); Spacer()
                     Text(hasCargo ? "\(totalCargoTons) tons" : "None").novaFont(.body).foregroundStyle(.white) }
            HStack { Text("Ammo:").novaFont(.body).foregroundStyle(.white); Spacer()
                     Text(ammoAboard > 0 ? "\(ammoAboard)" : "None").novaFont(.body).foregroundStyle(.white) }
            if let captureChance {
                HStack { Text("Capture Odds:").novaFont(.body).foregroundStyle(.white); Spacer()
                         Text("\(captureChance)%").novaFont(.body).foregroundStyle(.white) }
            }
            Text("\(creditsAboard) credits · \(energyAboard) energy")
                .novaFont(.caption).foregroundStyle(Color(white: 0.65))
            let cols = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
            LazyVGrid(columns: cols, spacing: 8) {
                fallbackButton("Energy", enabled: energyAboard > 0, action: onTakeEnergy)
                fallbackButton("Cargo", enabled: hasCargo, action: onTakeCargo)
                fallbackButton("Credits", enabled: creditsAboard > 0, action: onTakeCredits)
                fallbackButton("Ammo", enabled: ammoAboard > 0, action: onTakeAmmo)
                fallbackButton("Capture Ship", enabled: captureChance != nil, action: onCaptureShip)
                fallbackButton("Abort", enabled: true, action: onDismiss)
            }
        }
        .padding(20)
        .frame(maxWidth: 380)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(novaAmber.opacity(0.35)))
    }

    private func fallbackButton(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: enabled ? action : onRefused) {
            Text(title).novaFont(.button).foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 25)
                .background(Color(white: 0.25), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.novaPlain)
        .opacity(enabled ? 1 : 0.5)
    }
}


#Preview("Freighter, full hold") {
    PlunderView(
        graphics: nil,
        targetName: "Disabled Freighter",
        cargoLines: [
            PlunderLine(label: "Food", amount: "12"),
            PlunderLine(label: "Industrial Equipment", amount: "8"),
            PlunderLine(label: "Medical Supplies", amount: "4"),
        ],
        creditsAboard: 1250, ammoAboard: 6, energyAboard: 40,
        captureChance: 35,
        onTakeCargo: {}, onTakeCredits: {}, onTakeAmmo: {}, onTakeEnergy: {},
        onCaptureShip: {}, onDismiss: {})
    .frame(width: 900, height: 650)
    .preferredColorScheme(.dark)
}

#Preview("Empty hulk") {
    PlunderView(
        graphics: nil,
        targetName: "Disabled Shuttle",
        cargoLines: [],
        creditsAboard: 0, ammoAboard: 0, energyAboard: 0,
        captureChance: nil,
        onTakeCargo: {}, onTakeCredits: {}, onTakeAmmo: {}, onTakeEnergy: {},
        onCaptureShip: {}, onDismiss: {})
    .frame(width: 900, height: 650)
    .preferredColorScheme(.dark)
}

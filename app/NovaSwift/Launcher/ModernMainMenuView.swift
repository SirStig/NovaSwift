import SwiftUI

/// Presentation only; same `AppModel` flow as the authentic menu.
struct ModernMainMenuView: View {
    @EnvironmentObject private var model: AppModel

    @State private var appeared = false
    @State private var sheet: Sheet?
    private enum Sheet: String, Identifiable {
        case newPilot, openPilot, settings, about, plugins, importData
        var id: String { rawValue }
    }

    private let accent = Color(red: 0.86, green: 0.18, blue: 0.16)

    /// Not `novaResponsive()`, which never goes below 1×.
    private func buttonScale(_ width: CGFloat) -> CGFloat {
        let reference: CGFloat = 430
        return min(max(width / reference, 0.8), 1.0)
    }

    var body: some View {
        GeometryReader { geo in
        let scale = buttonScale(geo.size.width)
        ZStack {
            Image("NovaSwiftMenuBackground")
                .resizable()
                .aspectRatio(contentMode: .fill)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            LinearGradient(colors: [.clear, .black.opacity(0.45), .black.opacity(0.9)],
                           startPoint: .center, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                Spacer()

                pilotStatus

                VStack(spacing: 8 * scale) {
                    if !model.roster.isEmpty {
                        menuButton("Enter Ship", icon: "airplane.departure", prominent: true, scale: scale) {
                            if !model.enterShip() { sheet = .openPilot }
                        }
                    }
                    menuButton("New Pilot", icon: "person.crop.circle.badge.plus", scale: scale) { sheet = .newPilot }
                    menuButton("Open Pilot", icon: "folder", scale: scale) { sheet = .openPilot }
                    menuButton("Settings", icon: "gearshape", scale: scale) { sheet = .settings }
                    menuButton("About Nova Swift", icon: "info.circle", scale: scale) { sheet = .about }
                }
                .frame(maxWidth: 288)
                .padding(.bottom, 14)

                HStack(spacing: 10) {
                    smallButton("Plugins", "puzzlepiece.extension.fill", scale: scale) { sheet = .plugins }
                    #if os(macOS)
                    smallButton("Plugin Editor", "hammer.fill", scale: scale) { model.screen = .editor }
                    smallButton("Quit", "power", scale: scale) { NSApplication.shared.terminate(nil) }
                    #endif
                }
                .padding(.bottom, 34)
            }
            .padding(.horizontal, 24)
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 16)
            .animation(.spring(response: 0.55, dampingFraction: 0.85), value: appeared)
        }
        .preferredColorScheme(.dark)
        .overlay { dialogOverlay }
        .onAppear {
            withAnimation { appeared = true }
            model.audio.play(.uiSelect)
            model.prepareAudioAndData()   // ensure menu music is playing
        }
        .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder private var pilotStatus: some View {
        if let save = model.roster.selected {
            let ship = model.data.game?.ship(save.player.shipType)?.displayName
            VStack(spacing: 2) {
                Text(save.displayName)
                    .novaFont(.heading, weight: .bold).foregroundStyle(.white)
                Text([save.snapshot.ratingTitle.isEmpty ? "Harmless" : save.snapshot.ratingTitle, ship]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                    .novaFont(.caption).foregroundStyle(.white.opacity(0.7))
            }
            .padding(.bottom, 18)
        }
    }

    private func menuButton(_ title: String, icon: String, prominent: Bool = false, scale: CGFloat = 1,
                            action: @escaping () -> Void) -> some View {
        CursorButton {
            model.audio.play(.uiSelect); action()
        } label: {
            HStack(spacing: 10 * scale) {
                Image(systemName: icon).font(.callout.weight(.semibold)).frame(width: 18 * scale)
                Text(title).novaFont(.body, weight: .semibold, size: 14 * scale)
                Spacer()
            }
            .padding(.horizontal, 15 * scale).padding(.vertical, 9 * scale)
            .foregroundStyle(prominent ? Color.white : Color.white.opacity(0.92))
            .background {
                if prominent {
                    Capsule().fill(accent.opacity(0.9))
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay(Capsule().strokeBorder((prominent ? Color.white.opacity(0.3) : accent.opacity(0.35)), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.novaPlain)
    }

    private func smallButton(_ label: String, _ icon: String, scale: CGFloat = 1, action: @escaping () -> Void) -> some View {
        CursorButton {
            model.audio.play(.uiSelect); action()
        } label: {
            HStack(spacing: 7 * scale) {
                Image(systemName: icon)
                Text(label).font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12 * scale).padding(.vertical, 8 * scale)
            .foregroundStyle(.white.opacity(0.85))
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
        }
        .buttonStyle(.novaPlain)
    }

    @ViewBuilder private var dialogOverlay: some View {
        if let which = sheet {
            Group {
                switch which {
                case .newPilot:   NewPilotView(onClose: { sheet = nil })
                case .openPilot:  PilotListView(onClose: { sheet = nil })
                case .settings:   SettingsView(onClose: { sheet = nil })
                case .about:      AboutView(onClose: { sheet = nil })
                case .plugins:    PluginsView(onClose: { sheet = nil })
                case .importData: DataSetupWizard(onClose: { sheet = nil }, startAtImport: true)
                }
            }
            .transition(.opacity)
            .preferredColorScheme(.dark)
            .cursorCancel { sheet = nil }
            .cursorModal()
        }
    }
}

import SwiftUI
import NovaSwiftKit

/// 0x00488650, DLOG 4003. Item numbers are DITL indices; defaults from `NovaPrefs_ResetToDefaults`.
struct ClassicPreferencesView: View {
    @EnvironmentObject private var model: AppModel
    var onClose: () -> Void
    var onPortOptions: () -> Void

    @State private var showKeys = false
    @State private var showMoreKeys = false

    private func flag(_ kp: WritableKeyPath<GameSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.settings[keyPath: kp] },
                set: { model.settings[keyPath: kp] = $0; model.commitSettings() })
    }

    /// Stored inverted in the exe.
    private var hyperspace: Binding<Bool> {
        Binding(get: { !model.settings.noHyperspaceEffects },
                set: { model.settings.noHyperspaceEffects = !$0; model.commitSettings() })
    }

    private func step(_ kp: WritableKeyPath<GameSettings, Int>, by d: Int, max m: Int) {
        model.settings[keyPath: kp] = Swift.min(m, Swift.max(0, model.settings[keyPath: kp] + d))
        model.commitSettings()
    }

    private func label(_ list: Int, _ n: Int) -> String {
        model.data.game?.stringList(list)?.string(at: n + 1) ?? ""
    }

    var body: some View {
        let s = model.settings
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            ClassicDITLDialog(
                game: model.data.game, graphics: model.uiGraphics, id: 4003,
                fallbackSize: CGSize(width: 340, height: 300),
                texts: [4: label(136, s.soundVolumeStep),
                        23: s.brightnessStep < 7 ? label(139, s.brightnessStep) : ""],
                checks: [1: flag(\.shareProcessorTime), 7: flag(\.introMusic), 8: flag(\.playMovies),
                         9: flag(\.smokeTrails), 11: flag(\.shipAnimations), 12: flag(\.engineGlow),
                         13: flag(\.runningLights), 14: flag(\.weaponEffects),
                         17: flag(\.parallaxStarfield), 19: flag(\.ambientSounds),
                         20: hyperspace, 21: flag(\.checkForUpdates)],
                actions: [0: onClose, 15: { showKeys = true },
                          // 0x00488650: snd 154.
                          5: { step(\.soundVolumeStep, by: -1, max: 8); model.audio.play(.beep5) },
                          6: { step(\.soundVolumeStep, by: 1, max: 8); model.audio.play(.beep5) },
                          24: { step(\.brightnessStep, by: -1, max: 6) },
                          25: { step(\.brightnessStep, by: 1, max: 6) }],
                // Item 10 "Run in a window" is Windows only.
                hidden: [10],
                defaultItem: 0, cancelItem: 0)
            VStack {
                Spacer()
                Button("Back to Settings", action: onPortOptions)
                    .buttonStyle(.novaPlain)
                    .font(.footnote).foregroundStyle(.white.opacity(0.7))
                    .padding(.bottom, 12)
            }
        }
        .overlay {
            if showKeys {
                ClassicKeySettingsView(onClose: { showKeys = false },
                                       onMoreKeys: { showKeys = false; showMoreKeys = true })
                    .transition(.opacity)
            }
        }
        .overlay {
            if showMoreKeys {
                ControlsView(onClose: { showMoreKeys = false })
                    .preferredColorScheme(.dark)
                    .cursorHost()
                    .transition(.opacity)
            }
        }
    }
}

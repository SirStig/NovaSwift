import SwiftUI

/// Separate view so only it observes `CursorTargets`; on `RootView` every hover re-rendered the app.
private struct RootPadKeyboardLayer: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var registry = CursorTargets.shared

    var body: some View {
        if let request = model.padKeyboard, registry.activeHost == CursorTargets.rootHost {
            PadKeyboardView(request: request)
                .id(request.id)
                .transition(.opacity)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var menuAssets: MainMenuAssets?
    /// Menu art failed to decode: show the modern menu instead of loading forever.
    @State private var menuArtFailed = false
    #if os(tvOS)
    @ObservedObject private var padState = PadState.shared
    /// The simulator can't pair a pad.
    static let padGateDisabled: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["NOVASWIFT_NO_PAD_GATE"] != nil
        #else
        false
        #endif
    }()
    #endif

    @ViewBuilder private var brightnessVeil: some View {
        let gamma = Double(min(6, max(0, model.settings.brightnessStep)) * 10 + 70) / 100
        if gamma < 1 {
            Color.black.opacity(1 - gamma).ignoresSafeArea().allowsHitTesting(false)
        } else if gamma > 1 {
            Color.white.opacity((gamma - 1) * 0.5).blendMode(.plusLighter)
                .ignoresSafeArea().allowsHitTesting(false)
        }
    }

    var body: some View {
        ZStack {
            switch model.screen {
            case .launcher:
                LauncherView()
                    .transition(.opacity)
            case .mainMenu:
                if model.settings.modernMainMenu {
                    ModernMainMenuView()
                        .transition(.opacity)
                } else if let assets = menuAssets {
                    AuthenticMainMenuView(assets: assets)
                        .transition(.opacity)
                } else if menuArtFailed {
                    ModernMainMenuView()
                        .transition(.opacity)
                } else {
                    // `entersGame: false` so this doesn't auto-advance into the saved pilot.
                    LoadingView(entersGame: false).transition(.opacity)
                }
            case .loading:
                LoadingView()
                    .transition(.opacity)
            case .game:
                GameContainerView()
                    .transition(.opacity)
            case .editor:
                #if os(macOS)
                PluginEditorView(onClose: { model.screen = .mainMenu })
                    .transition(.opacity)
                #else
                Color.black.onAppear { model.screen = .mainMenu }
                #endif
            }

            // Original gamma is step * 10 + 70 percent (0x00416100); approximated with a black or white veil.
            brightnessVeil

            if let scenario = model.pendingIntro {
                IntroSequenceView(scenario: scenario) {
                    model.pendingIntro = nil
                    model.offerTutorialAfterNewPilot()
                }
                .transition(.opacity)
                .zIndex(10)
            }

            if model.pendingTutorialOffer {
                TutorialOfferView(
                    onStart: { model.startTutorial(exit: .play) },
                    onSkip: { model.skipTutorialOffer() })
                    .transition(.opacity)
                    .zIndex(11)
            }

            if let exit = model.tutorial {
                TutorialContainerView(
                    finishLabel: exit == .play ? "Begin Your Journey" : "Return to Menu",
                    onFinish: { model.finishTutorial() })
                    .transition(.opacity)
                    .zIndex(12)
            }

            if let packs = model.hdPromptPacks {
                HDGraphicsPromptView(packNames: packs,
                                     onEnable: { model.enableHDGraphics() },
                                     onDecline: { model.declineHDGraphics() })
                    // Above any open modal, or the pad cursor can't reach these buttons.
                    .environment(\.cursorLayer, 900)
                    .transition(.opacity)
                    .zIndex(13)
            }

            debugControls

            // `.id` so each request starts with its own text and suggestions.
            NovaAlertLayer(host: CursorTargets.rootHost)
                .zIndex(47)

            // Only without a sheet; a sheet's `.cursorHost()` shows the keyboard itself.
            RootPadKeyboardLayer()
                .zIndex(48)

            // Hidden in the Plugin Editor, a mouse-and-keyboard tool.
            if model.screen != .editor {
                ControllerCursorOverlay()
                    .zIndex(50)
            }

            #if os(tvOS)
            // Controller required on tvOS; matches GCSupportedGameControllers (ExtendedGamepad) in Info.plist.
            if !padState.isConnected, !Self.padGateDisabled {
                ControllerRequiredView()
                    .zIndex(60)
                    .transition(.opacity)
            }
            #endif
        }
        .environment(\.novaDebugEnabled, model.settings.uiDebugOverlay)
        .environment(\.novaUIScale, model.settings.uiScale)   // "Overall UI scale"
        .environment(\.novaTheme, model.uiTheme)              // cölr interface theme
        #if os(tvOS)
        // Swallow Menu/B, or tvOS suspends the app on an unhandled Menu press.
        .focusable()
        .onExitCommand { }
        // tvOS's automatic button style draws huge focus cards that overflow fixed-size panels.
        .buttonStyle(TVCompactButtonStyle())
        #endif

        .animation(.easeInOut(duration: 0.25), value: model.screen)
        .animation(.easeInOut(duration: 0.3), value: model.pendingIntro != nil)
        .animation(.easeInOut(duration: 0.3), value: model.pendingTutorialOffer)
        .animation(.easeInOut(duration: 0.3), value: model.tutorial != nil)
        .task(id: model.data.dataStamp) {
            // Retry after every reload: a partial import fails this decode and the failure must not latch.
            if menuAssets == nil, model.data.game != nil {
                menuAssets = MainMenuAssets.load(model.data.game)
                // Only complete data that still won't decode counts as an art failure.
                menuArtFailed = menuAssets == nil && model.data.isBaseDataComplete
            }
        }
        .onChange(of: model.data.isBaseDataComplete) { _, complete in
            // Advance only on complete data, and not while the Wi-Fi receiver is live (advancing kills the server mid-upload).
            if complete, model.screen == .launcher, !model.webImportActive {
                model.screen = .mainMenu
            }
        }
        .onChange(of: model.webImportActive) { _, active in
            if !active, model.data.isBaseDataComplete, model.screen == .launcher {
                model.screen = .mainMenu
            }
        }
        .onAppear {
            model.data.reload()
            model.prepareAudioAndData()
            #if canImport(GameKit)
            // Env skip for automated runs, where the sign-in sheet blocks screenshots.
            if ProcessInfo.processInfo.environment["NOVASWIFT_NO_GAMECENTER"] == nil {
                model.gameCenter.authenticate()   // sign in for online co-op (safe if already signed in)
            }
            #endif
            #if canImport(CloudKit)
            Task { await model.syncGameDataWithCloud() }
            #endif
            #if DEBUG
            if ProcessInfo.processInfo.environment["NOVASWIFT_UI_DEBUG"] != nil {
                model.settings.uiDebugOverlay = true
            }
            if ProcessInfo.processInfo.environment["NOVASWIFT_AUTOPLAY"] != nil,
               model.data.hasBaseData {
                // Debug builds only, so a stray env var can't bypass the menu in release.
                model.finishLoadingIntoGame()
                return
            }
            #endif
            if model.data.isBaseDataComplete, model.screen == .launcher {
                model.screen = .mainMenu
            }
        }
    }

    @ViewBuilder private var debugControls: some View {
        #if !os(tvOS)
        Button(action: toggleDebug) { Color.clear }
            .buttonStyle(.plain)   // not .novaPlain: 0×0 and hidden, nothing to cursor-click
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
            .keyboardShortcut("d", modifiers: [.command, .shift])
        #endif

        if model.settings.uiDebugOverlay {
            VStack {
                CursorButton(action: toggleDebug) {
                    Label("UI DEBUG · ⇧⌘D to exit", systemImage: "ruler")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.black.opacity(0.8), in: Capsule())
                        .foregroundStyle(.green)
                        .overlay(Capsule().strokeBorder(.green.opacity(0.5)))
                }
                .padding(.top, 8)
                Spacer()
            }
            .zIndex(20)
            .transition(.opacity)
        }
    }

    private func toggleDebug() {
        model.settings.uiDebugOverlay.toggle()
        model.commitSettings()
    }
}
#if os(tvOS)
private struct ControllerRequiredView: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            VStack(spacing: 26) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 96))
                    .foregroundStyle(LinearGradient(colors: [.white, novaAmber],
                                                    startPoint: .top, endPoint: .bottom))
                Text("Connect a Game Controller")
                    .novaFont(.title, weight: .bold, size: 34)
                    .foregroundStyle(.white)
                Text("NovaSwift needs a game controller — an Xbox, PlayStation, or other Bluetooth pad. The Siri Remote can't fly a starship.")
                    .novaFont(.body, size: 20)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 760)
                    .fixedSize(horizontal: false, vertical: true)
                Label("Pair one in Settings → Remotes & Devices → Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                    .novaFont(.caption, size: 17)
                    .foregroundStyle(novaAmber)
                ProgressView()
                    .tint(novaAmber)
                    .padding(.top, 6)
            }
            .padding(60)
        }
    }
}
#endif


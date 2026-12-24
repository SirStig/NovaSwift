import SwiftUI
import NovaSwiftKit
import NovaSwiftStory
#if os(macOS)
import AppKit
#endif

/// Opening pauses the sim. Add new features as rows here, not as HUD buttons.
struct GameMenuView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @ObservedObject var hud: GameHUDModel
    var onResume: () -> Void
    var onOpenMap: () -> Void
    /// Via `GameContainerView.saveGame` so the ship's in-flight position is captured.
    var onSave: (AppModel.SaveReason) -> Void = { _ in }
    var showDebug: Bool = false
    var onOpenDebug: () -> Void = {}

    @State private var showSettings = false
    @State private var storyModel: StoryGuideModel?
    @State private var showPlayerInfo = false
    @State private var showMissions = false
    @State private var info: String?
    @State private var showMultiplayer = false

    private let amber = Color(red: 1.0, green: 0.7, blue: 0.28)

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onResume() }

            panel
                .frame(maxWidth: 340, maxHeight: .infinity, alignment: .top)
                .background(.ultraThinMaterial)
                .overlay(alignment: .trailing) {
                    Rectangle().fill(.white.opacity(0.08)).frame(width: 1)
                }
                .transition(.move(edge: .leading).combined(with: .opacity))

            if showPlayerInfo, let graphics = model.uiGraphics {
                ZStack {
                    Color.black.opacity(0.5).ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { showPlayerInfo = false }
                        .transition(.opacity)
                    PlayerInfoView(graphics: graphics, pilot: model.pilot,
                                   onJettison: { jettisonCargo() },
                                   onDone: { showPlayerInfo = false })
                        .transition(.opacity)
                }
                .cursorCancel { showPlayerInfo = false }
                .cursorModal()
            }

            if showMissions, let graphics = model.uiGraphics, let game = model.data.game {
                MissionInfoView(graphics: graphics, game: game, pilot: model.pilot,
                                onClose: { showMissions = false })
                    .transition(.opacity)
            }
        }
        .novaResponsive()
        .cursorCancel(onResume)
        .cursorModal()
        .sheet(isPresented: $showSettings) {
            SettingsView(onClose: { showSettings = false })
                .frame(minWidth: 640, minHeight: 580)
                .preferredColorScheme(.dark)
                .cursorHost()
        }
        // On iPhone a `.sheet` is a partial card and the 900 pt macOS width floor overflows it.
        #if os(iOS)
        .fullScreenCover(isPresented: storyGuidePresented) { storyGuideContent.cursorHost() }
        #else
        .sheet(isPresented: storyGuidePresented) {
            storyGuideContent.frame(minWidth: 900, minHeight: 620).cursorHost()
        }
        #endif
        .novaAlert("Notice", isPresented: Binding(get: { info != nil },
                                                   set: { if !$0 { info = nil } }),
                   message: info ?? "", buttons: [.cancel("OK")])
        .sheet(isPresented: $showMultiplayer) {
            MultiplayerHubView(
                onEnterFlight: { showMultiplayer = false; onResume() },
                onClose: { showMultiplayer = false })
                .cursorHost()
        }
    }

    private var storyGuidePresented: Binding<Bool> {
        Binding(get: { storyModel != nil }, set: { if !$0 { storyModel = nil } })
    }

    @ViewBuilder private var storyGuideContent: some View {
        if let storyModel {
            StoryGuideView(model: storyModel,
                           onClose: { self.storyModel = nil },
                           onAbort: { abortMission($0) })
                .preferredColorScheme(.dark)
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(.white.opacity(0.12))
            ScrollView {
                VStack(spacing: 2) {
                    row("Resume", "play.fill", tint: amber) { onResume() }
                    row("Galaxy Map", "map.fill") { onResume(); onOpenMap() }
                    row("Pilot Info", "person.crop.circle") {
                        if model.uiGraphics != nil { showPlayerInfo = true }
                        else { info = "Import your EV Nova data to view pilot info." }
                    }
                    row("Missions", "list.bullet.clipboard") {
                        if model.uiGraphics != nil, model.data.game != nil { showMissions = true }
                        else { info = "Import your EV Nova data to view missions." }
                    }
                    row("Story Guide", "point.3.connected.trianglepath.dotted") {
                        openStoryGuide()
                    }
                    row("Preferences", "gearshape.fill") { showSettings = true }
                    row("Report Issue", "ladybug.fill") {
                        let context = [hud.systemName, hud.shipName]
                            .filter { !$0.isEmpty }.joined(separator: " · ")
                        openURL(NovaLinks.reportIssueURL(context: context))
                    }
                    #if os(macOS)
                    // Full screen lets macOS Game Mode engage (GCSupportsGameMode).
                    row("Full Screen", "arrow.up.left.and.arrow.down.right") {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    }
                    #endif
                    if showDebug {
                        row("Debug Suite", "ladybug.fill",
                            tint: Color(red: 0.35, green: 0.95, blue: 0.5)) { onOpenDebug() }
                    }

                    sectionGap
                    row(model.session.isActive ? "Multiplayer — \(model.session.lobbyName)" : "Multiplayer",
                        "person.2.fill",
                        tint: model.session.isActive ? amber : .white) {
                        showMultiplayer = true
                    }

                    sectionGap
                    row("Save Pilot", "square.and.arrow.down") {
                        // The original saves only on leaving a spaceport.
                        guard model.settings.enhancements.frequentAutosave else {
                            info = "Pilots are saved when you leave a spaceport. Quitting in flight returns you to your last launch."
                            return
                        }
                        onSave(.manual)
                        info = model.pilot.rosterID != nil
                            ? "Pilot saved (\(model.pilot.state.pilotName))."
                            : "This session isn't a roster pilot yet — start one from the main menu to save."
                    }
                    row("Load Pilot", "folder") {
                        onSave(.manual)
                        model.returnToMainMenu()
                    }

                    sectionGap
                    row("Main Menu", "rectangle.portrait.and.arrow.right", tint: .red) {
                        onSave(.manual)   // save on the way out
                        model.returnToMainMenu()
                    }
                }
                .padding(12)
            }
            .cursorScrollable()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            AppLogo().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(hud.shipName.isEmpty ? "NOVA SWIFT" : hud.shipName)
                    .novaFont(.heading).foregroundStyle(amber)
                if !hud.systemName.isEmpty {
                    Text(hud.systemName).novaFont(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            CursorButton(action: onResume) {
                Image(systemName: "xmark").font(.subheadline.weight(.bold))
                    .padding(8).background(.ultraThinMaterial, in: Circle())
            }
        }
        .padding(16)
    }

    private func openStoryGuide() {
        guard let game = model.data.game else {
            info = "Load your EV Nova data to view your pilot log."
            return
        }
        storyModel = .over(game, player: model.pilot.state, plugins: model.data.plugins)
    }

    /// No live scene here, so no pods; the ship's hold syncs on the next rebuild (UI-13).
    private func jettisonCargo() {
        guard let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state)
        _ = engine.jettisonCargo(docked: true)
        model.pilot.state = engine.player
        model.pilot.save()
    }

    private func abortMission(_ missionID: Int) {
        guard let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state)
        engine.abortMission(missionID)
        model.pilot.state = engine.player
        model.pilot.save()
        storyModel?.update(player: model.pilot.state)
    }

    private var sectionGap: some View {
        Divider().overlay(.white.opacity(0.08)).padding(.vertical, 6)
    }

    private func row(_ title: String, _ icon: String, tint: Color = .white,
                     _ action: @escaping () -> Void) -> some View {
        CursorButton {
            model.audio.play(.uiSelect)
            action()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.body)
                    .frame(width: 26)
                    .foregroundStyle(tint == .white ? amber : tint)
                Text(title).novaFont(.button, weight: .medium).foregroundStyle(tint)
                Spacer()
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.novaPlain)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.05)))
    }
}

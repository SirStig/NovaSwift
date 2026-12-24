import SwiftUI
import NovaSwiftKit
import NovaSwiftStory

extension StoryGuideModel {
    static func over(_ game: NovaGame, player: PlayerState? = nil, plugins: [PluginBundle] = []) -> StoryGuideModel {
        let pilot = player ?? StoryGuideModel.starterPilot(for: game)
        return StoryGuideModel(game: game, player: pilot, plugins: plugins)
    }

    static func starterPilot(for game: NovaGame) -> PlayerState {
        let startSystem = game.startingSystem()?.id ?? 128
        let ship = game.ships().first?.id ?? 128
        return PlayerState(pilotName: "New Pilot", shipType: ship,
                           credits: 10_000, currentSystem: startSystem)
    }
}

extension View {
    func storyGuideSheet(isPresented: Binding<Bool>, model: StoryGuideModel,
                         initialStorylineKey: String? = nil) -> some View {
        #if os(iOS)
        return fullScreenCover(isPresented: isPresented) {
            StoryGuideView(model: model, onClose: { isPresented.wrappedValue = false },
                          initialStorylineKey: initialStorylineKey)
                .preferredColorScheme(.dark)
                .cursorHost()
        }
        #else
        return sheet(isPresented: isPresented) {
            StoryGuideView(model: model, onClose: { isPresented.wrappedValue = false },
                          initialStorylineKey: initialStorylineKey)
                .frame(minWidth: 900, minHeight: 620)
                .cursorHost()
        }
        #endif
    }
}

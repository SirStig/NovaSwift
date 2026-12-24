import SwiftUI
import NovaSwiftKit
import NovaSwiftStory

// Not in the original; gated by `GameSettings.showMissionStorylineTags` at each call site.

struct StorylineTagBadge: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "book.pages.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color(red: 0.98, green: 0.75, blue: 0.35))
        }
        .buttonStyle(.novaPlain)
        .accessibilityLabel("Continues the \(title) storyline")
        .help("Continues the \(title) storyline — open in Story Guide")
    }
}

extension View {
    func storylineGuideSheet(isPresented: Binding<Bool>, game: NovaGame,
                             player: @escaping () -> PlayerState, storylineKey: String?) -> some View {
        modifier(StorylineGuideSheetModifier(isPresented: isPresented, game: game,
                                             player: player, storylineKey: storylineKey))
    }
}

private struct StorylineGuideSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let game: NovaGame
    let player: () -> PlayerState
    let storylineKey: String?

    @State private var model: StoryGuideModel?

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, presented in
                if presented, model == nil { model = StoryGuideModel.over(game, player: player()) }
            }
            .background {
                if let model {
                    Color.clear
                        .storyGuideSheet(isPresented: $isPresented, model: model,
                                         initialStorylineKey: storylineKey)
                }
            }
    }
}

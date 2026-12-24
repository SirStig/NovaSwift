import SwiftUI

/// 0x004982a0: every story text is its own modal dialog, shown in queue order.
struct StoryTextOverlay: View {
    @ObservedObject var services: AppGameServices
    @EnvironmentObject private var model: AppModel
    @StateObject private var movie = DescMoviePlayback()

    var body: some View {
        if let story = services.storyText {
            let descID = services.storyDescID
            ZStack {
                Color.black.opacity(0.5).ignoresSafeArea()
                NovaDialog(title: story.title.isEmpty ? "Mission" : story.title,
                           width: 480,
                           buttons: [NovaDialogButton(title: "OK", isDefault: true) {
                               movie.finish(descID: descID, data: model.data) { services.storyText = nil }
                           }]) {
                    Text(story.text)
                        .novaFont(.body)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DescMovieOverlay(playback: movie)
            }
            .transition(.opacity)
            .onAppear { movie.begin(descID: descID, data: model.data) }
            .onChange(of: services.storyQueue.count) { _, _ in
                if services.storyText != nil { movie.begin(descID: services.storyDescID, data: model.data) }
            }
        }
    }
}

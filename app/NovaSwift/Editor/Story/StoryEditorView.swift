#if os(macOS)
import SwiftUI
import NovaSwiftKit

struct StoryEditorView: View {
    @ObservedObject var model: EditorModel
    @StateObject private var analysis = StoryAnalysisModel.shared
    @StateObject private var ui = StoryUIState()

    var body: some View {
        HSplitView {
            StoryLeftPane(model: model, analysis: analysis, ui: ui)
                .frame(minWidth: 240, idealWidth: 280, maxWidth: 300)
            StoryGraphView(model: model, analysis: analysis, ui: ui)
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            StoryRightPane(model: model, analysis: analysis, ui: ui)
                .frame(minWidth: 300, idealWidth: 340, maxWidth: 360)
        }
        .onAppear { analysis.refresh(model, immediate: true) }
        .onChange(of: model.revision) { _, _ in analysis.refresh(model) }
        .onChange(of: model.selection) { _, sel in
            if let sel, sel.type == NovaType.mission || sel.type == FourCharCode("crön")!, analysis.graph.indexByKey[sel] != nil {
                ui.inspect = .node(sel)
            }
        }
    }
}
#endif

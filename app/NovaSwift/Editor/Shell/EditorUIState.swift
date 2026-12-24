#if os(macOS)
import SwiftUI
import NovaSwiftKit

@MainActor
final class EditorUIState: ObservableObject {
    @Published var searchTick = 0
    @Published var refsTick = 0
    @Published var renumberTarget: ResourceKey?
    @Published var rawMode = false
    @Published var focusField: String?
}
#endif

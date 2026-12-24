import SwiftUI

struct DevStatePane: View {
    @EnvironmentObject private var model: AppModel
    let debug: DebugController

    var body: some View {
        DebugGameStateView(debug: debug, embedded: true)
            .environmentObject(model.pilot)
    }
}

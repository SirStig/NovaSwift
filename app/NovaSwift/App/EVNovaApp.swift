import SwiftUI

@main
struct NovaSwiftApp: App {
    @StateObject private var model = AppModel()

    init() {
        HangWatchdog.shared.start()
        CrashDiagnostics.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                #if os(macOS)
                .frame(minWidth: 960, minHeight: 640)
                #endif
                .preferredColorScheme(.dark)
        }
        #if os(macOS) && DEBUG
        .commands {
            CommandMenu("Debug") {
                Button("Toggle Window Stress (60 s)") {
                    if WindowStress.isRunning { WindowStress.stop() } else { WindowStress.start(seconds: 60) }
                }
                .keyboardShortcut("w", modifiers: [.control, .option, .command])
            }
        }
        #endif
        #if !os(tvOS)
        // Standard macOS title bar so window controls never overlay the HUD.
        .windowResizability(.contentMinSize)
        #endif
    }
}

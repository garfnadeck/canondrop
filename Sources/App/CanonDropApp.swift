import SwiftUI

@main
struct CanonDropApp: App {
    @State private var manager = TransferManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(manager)
                .preferredColorScheme(manager.settings.appTheme.colorScheme)
                .tint(manager.settings.appTheme.accent)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                manager.networkMonitor.refreshInterfaces()
            }
        }
    }
}

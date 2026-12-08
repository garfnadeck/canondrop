import SwiftUI

@main
struct CanonDropApp: App {
    @State private var manager = TransferManager()
    @State private var showSplash = true
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                    .environment(manager)

                if showSplash {
                    SplashScreenView(theme: manager.settings.appTheme) {
                        withAnimation(.easeOut(duration: 0.28)) {
                            showSplash = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(10)
                }
            }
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

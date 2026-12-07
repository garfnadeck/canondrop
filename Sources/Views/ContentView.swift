import SwiftUI

struct ContentView: View {
    @Environment(TransferManager.self) private var manager

    var body: some View {
        TabView {
            DashboardView()
                .tabItem {
                    Label("Receptor", systemImage: "antenna.radiowaves.left.and.right")
                }

            LiveViewScreen()
                .tabItem {
                    Label("Live View", systemImage: "video.fill")
                }

            GalleryView()
                .tabItem {
                    Label("Recebidas", systemImage: "photo.on.rectangle.angled")
                }
                .badge(manager.transferredItems.count)

            CameraSetupView()
                .tabItem {
                    Label("Guia Canon", systemImage: "camera")
                }

            SettingsView()
                .tabItem {
                    Label("Ajustes", systemImage: "gearshape")
                }
                .badge(manager.otaUpdater.hasUpdate ? "!" : nil)
        }
        .tint(manager.settings.appTheme.accent)
    }
}

import SwiftUI

enum AppTab: Hashable { case home, apps, downloads, certificates, settings }

struct ContentView: View {
    @State private var selection: AppTab = .home
    var body: some View {
        TabView(selection: $selection) {
            HomeView(selection: $selection)
                .tabItem {
                    Label("首页", systemImage: "house.fill")
                }
                .tag(AppTab.home)

            AppsView()
                .tabItem {
                    Label("应用", systemImage: "apps.iphone")
                }
                .tag(AppTab.apps)

            DownloadsView()
                .tabItem {
                    Label("下载", systemImage: "arrow.down.circle")
                }
                .tag(AppTab.downloads)

            CertificatesView()
                .tabItem {
                    Label("证书", systemImage: "lock.shield")
                }
                .tag(AppTab.certificates)

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
    }
}

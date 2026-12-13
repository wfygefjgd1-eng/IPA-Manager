import SwiftUI

@main
struct IPAGaNApp: App {
    @StateObject private var appState = AppState()

    init() {
        AppFileManager.shared.ensureDirectoryStructure()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
        }
    }
}

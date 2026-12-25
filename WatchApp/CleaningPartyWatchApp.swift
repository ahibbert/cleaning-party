import SwiftUI

@main
struct CleaningPartyWatchApp: App {
    @StateObject private var store = WatchCompanionStore.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                WatchPartyHomeView()
                    .environmentObject(store)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { store.refresh() }
            }
            .onOpenURL { url in
                if url == URL(string: "cleaningparty-watch://party") { store.refresh() }
            }
        }
    }
}

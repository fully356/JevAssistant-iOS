import SwiftUI

@main
struct JevAssistantApp: App {

    @StateObject private var prefs = Prefs.shared

    init() {
        // A hairline look, matching the app's own surfaces rather than the
        // system default, so the analysis cards sit on the same plane.
        UITableView.appearance().backgroundColor = .clear
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(prefs)
                .tint(.accentColor)
                // The share extension hands conversations over as a
                // jevassistant:// URL (see ShareHandoff for why not an App Group).
                .onOpenURL { url in
                    PendingShareWatcher.shared.receive(url: url)
                }
        }
    }
}

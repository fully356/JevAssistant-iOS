import SwiftUI

struct RootView: View {

    @EnvironmentObject private var prefs: Prefs
    @StateObject private var engine = AnalysisEngine()
    @State private var tab: Tab = .analyze

    enum Tab: Hashable { case analyze, live, knowledge, settings }

    var body: some View {
        TabView(selection: $tab) {
            AnalyzeView()
                .environmentObject(engine)
                .tabItem { Label("分析", systemImage: "sparkles") }
                .tag(Tab.analyze)

            LiveView(onAnalyze: { tab = .analyze })
                .environmentObject(engine)
                .tabItem { Label("直播", systemImage: "dot.radiowaves.left.and.right") }
                .tag(Tab.live)

            KnowledgeView()
                .tabItem { Label("知识库", systemImage: "books.vertical") }
                .tag(Tab.knowledge)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .onAppear {
            PendingShareWatcher.shared.start(prefs: prefs)
            KeyboardConfigPublisher.publish(from: prefs)
            applyLaunchTab()
        }
    }

    /// `-startTab knowledge` opens straight to a tab. Used by UI tests and by
    /// the screenshot pass; harmless in normal use since nothing passes it.
    private func applyLaunchTab() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-startTab"), i + 1 < args.count else { return }
        switch args[i + 1] {
        case "live": tab = .live
        case "knowledge": tab = .knowledge
        case "settings": tab = .settings
        default: tab = .analyze
        }
    }
}

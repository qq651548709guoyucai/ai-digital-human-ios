import SwiftUI

struct ContentView: View {
    @EnvironmentObject var configStore: ConfigStore
    @EnvironmentObject var generator: Generator
    @State private var registry = ModelRegistry()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                GenerateView(registry: registry)
                    .navigationTitle("生成")
            }
            .tabItem { Label("生成", systemImage: "wand.and.stars") }
            .tag(0)

            NavigationStack {
                HistoryView()
                    .navigationTitle("历史")
            }
            .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
            .tag(1)

            NavigationStack {
                SettingsView()
                    .navigationTitle("设置")
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
            .tag(2)
        }
        .tint(.blue)
    }
}

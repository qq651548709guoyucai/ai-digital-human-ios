import SwiftUI

struct ContentView: View {
    @EnvironmentObject var configStore: ConfigStore
    @EnvironmentObject var generator: Generator
    @State private var registry = ModelRegistry()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                OneShotView(registry: registry)
                    .navigationTitle("一键成片")
            }
            .tabItem { Label("一键成片", systemImage: "wand.and.rays") }
            .tag(0)

            NavigationStack {
                SingingView()
                    .navigationTitle("AI唱歌")
            }
            .tabItem { Label("AI唱歌", systemImage: "music.mic") }
            .tag(1)

            NavigationStack {
                GenerateView(registry: registry)
                    .navigationTitle("分步生成")
            }
            .tabItem { Label("分步", systemImage: "wand.and.stars") }
            .tag(2)

            NavigationStack {
                HistoryView()
                    .navigationTitle("历史")
            }
            .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
            .tag(3)

            NavigationStack {
                SettingsView()
                    .navigationTitle("设置")
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
            .tag(4)
        }
        .tint(.blue)
    }
}

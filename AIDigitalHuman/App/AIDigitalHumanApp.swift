import SwiftUI

@main
struct AIDigitalHumanApp: App {
    @StateObject private var configStore: ConfigStore
    @StateObject private var generator: Generator
    @StateObject private var idStore: ModelIDStore

    init() {
        let cs = ConfigStore()
        let reg = ModelRegistry()
        _configStore = StateObject(wrappedValue: cs)
        _generator = StateObject(wrappedValue: Generator(configStore: cs, registry: reg))
        _idStore = StateObject(wrappedValue: ModelIDStore.shared)
    }

    var body: some Scene {
        WindowGroup {
            UpdateGate {
                LicenseGate {
                    ContentView()
                        .environmentObject(configStore)
                        .environmentObject(generator)
                        .environmentObject(idStore)
                }
            }
        }
    }
}

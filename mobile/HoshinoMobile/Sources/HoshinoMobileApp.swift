import SwiftUI

@main
struct HoshinoMobileApp: App {
    @StateObject private var client = BridgeClient()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(client)
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        // Pick up a bridge config pushed by the Windows app while we were in the background,
                        // and reconnect to refresh state.
                        _ = client.loadConfigFromDocuments()
                        if client.isConfigured {
                            client.connect()
                        }
                    }
                }
        }
    }
}

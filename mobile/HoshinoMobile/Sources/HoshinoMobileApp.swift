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
                        let beforeUrl = client.serverUrl
                        let beforeToken = client.token
                        _ = client.loadConfigFromDocuments()
                        let changed = beforeUrl != client.serverUrl || beforeToken != client.token
                        if client.isConfigured && (changed || !client.connected) {
                            client.connect(announce: false)
                        }
                    }
                }
        }
    }
}

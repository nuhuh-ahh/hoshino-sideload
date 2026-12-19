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
                        // Pick up a bridge config / pairing file pushed by the Windows app while
                        // we were in the background, then reconnect or re-check the on-device tunnel.
                        let beforeUrl = client.serverUrl
                        let beforeToken = client.token
                        _ = client.loadConfigFromDocuments()
                        let changed = beforeUrl != client.serverUrl || beforeToken != client.token
                        if client.localMode {
                            if !client.localOnDevice { client.connect(announce: false) }
                            else { Task { await client.refreshLocal() } }
                        } else if client.isConfigured && (changed || !client.connected) {
                            client.connect(announce: false)
                        } else if client.hasLocalPairing && client.preferLocal {
                            client.connect(announce: false)
                        }
                    }
                }
        }
    }
}

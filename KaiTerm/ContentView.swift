import SwiftUI

struct ContentView: View {
    @StateObject private var connection = ConnectionController()
    @StateObject private var sync = SyncViewModel()
    @StateObject private var settings = SettingsViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var workspaceIdentity = UUID()

    var body: some View {
        NavigationStack {
            HomeScreen(connection: connection, sync: sync, settings: settings)
        }
        .id(workspaceIdentity)
        .preferredColorScheme(.dark)
        .tint(settings.accentColor)
        .environment(\.kaiTermAccent, settings.accentColor)
        .alert("Verify host key", isPresented: $connection.isShowingHostKey) {
            Button("Cancel", role: .cancel) {
                connection.resolveHostKey(accepted: false)
            }
            Button("Connect") {
                connection.resolveHostKey(accepted: true)
            }
        } message: {
            Text(connection.hostKeyFingerprint)
        }
        .alert("Connection failed", isPresented: $connection.isShowingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(connection.errorMessage)
        }
        .alert("Unsupported mobile SSH options", isPresented: $connection.isShowingOptionsWarning) {
            Button("Cancel", role: .cancel) { connection.resolveOptionsWarning(.cancel) }
            Button("Connect and remember") { connection.resolveOptionsWarning(.connectAndRemember) }
            Button("Connect") { connection.resolveOptionsWarning(.connect) }
        } message: {
            Text(connection.optionsWarningMessage)
        }
        .alert("Cloud Sync Conflict", isPresented: Binding(get: { sync.state.conflictPending }, set: { _ in })) {
            Button("Download Cloud Config") { sync.resolveConflict(downloadCloud: true) }
                .disabled(sync.state.resolvingConflict)
            Button("Upload Current Config") { sync.resolveConflict(downloadCloud: false) }
                .disabled(sync.state.resolvingConflict)
        } message: {
            Text("Cloud settings changed before this device finished uploading. Choose which configuration should win now.")
        }
        .task {
            sync.checkRemoteUpdates()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                sync.checkRemoteUpdates()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                sync.checkRemoteUpdates()
                TerminalSessionManager.shared.probeSessions()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kaiTermCloudDownloaded)) { _ in
            workspaceIdentity = UUID()
        }
    }
}

#Preview {
    ContentView()
}

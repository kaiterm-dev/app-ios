import SwiftUI

struct TerminalWorkspaceScreen: View {
    let sessionIDs: [String]
    let preferSplit: Bool
    let replicateInput: Bool
    @ObservedObject var settings: SettingsViewModel
    @State private var primaryID: String
    @State private var secondaryID: String?
    @State private var layoutMode: Int
    @State private var showClusterStartupPrompt = false
    @State private var showingClusterOpening: Bool
    @ObservedObject private var sessionManager = TerminalSessionManager.shared
    @Environment(\.dismiss) private var dismiss

    init(sessionIDs: [String], preferSplit: Bool, replicateInput: Bool = false, settings: SettingsViewModel) {
        self.sessionIDs = sessionIDs
        self.preferSplit = preferSplit
        self.replicateInput = replicateInput
        self.settings = settings
        _primaryID = State(initialValue: sessionIDs.first ?? "")
        _secondaryID = State(initialValue: sessionIDs.dropFirst().first)
        _layoutMode = State(initialValue: preferSplit && sessionIDs.count > 1 ? 1 : 0)
        _showingClusterOpening = State(initialValue: replicateInput)
    }

    private var available: [ManagedTerminalSession] {
        sessionIDs.compactMap(sessionManager.session(for:))
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 700
            let split = wide && layoutMode > 0 && available.count > 1 && secondaryID != nil
            let stacked = geometry.size.width >= 1000 && layoutMode == 2
            VStack(spacing: 0) {
                // Only a cluster gets the tab strip; a single terminal has nothing to switch between.
                if replicateInput {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            if replicateInput {
                                Button {
                                    showingClusterOpening = true
                                } label: {
                                    Text("Opening \(finishedCount)/\(available.count)").lineLimit(1)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(showingClusterOpening ? nil : .gray)
                            }
                            ForEach(available) { managed in
                                Button {
                                    showingClusterOpening = false
                                    if split && managed.id != primaryID { secondaryID = managed.id } else { primaryID = managed.id }
                                } label: {
                                    Text(sessionManager.titles[managed.id] ?? managed.name).lineLimit(1)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(!showingClusterOpening && (managed.id == primaryID || split && managed.id == secondaryID) ? nil : .gray)
                            }
                            if wide && available.count > 1 {
                                Button {
                                    layoutMode = geometry.size.width >= 1000 ? (layoutMode + 1) % 3 : (layoutMode == 0 ? 1 : 0)
                                } label: {
                                    Label(!split ? "Split terminals" : stacked ? "Use tabs" : geometry.size.width >= 1000 ? "Stack terminals" : "Use tabs", systemImage: stacked ? "rectangle.split.1x2" : "rectangle.split.2x1")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                    }
                }
                if replicateInput && showingClusterOpening {
                    ClusterOpeningView(
                        sessions: available,
                        status: { sessionManager.status(for: $0) },
                        open: { id in
                            primaryID = id
                            showingClusterOpening = false
                        },
                        background: { dismiss() },
                        close: closeCluster
                    )
                } else if split {
                    if stacked {
                        VStack(spacing: 1) {
                            terminal(primaryID)
                            terminal(secondaryID ?? "")
                        }
                    } else {
                        HStack(spacing: 1) {
                            terminal(primaryID)
                            terminal(secondaryID ?? "")
                        }
                    }
                } else {
                    terminal(primaryID)
                }
            }
        }
        .onAppear {
            if replicateInput,
               settings.text("mobile_after_connection_actions", "ask") == "ask",
               !clusterStartupActions.isEmpty {
                showClusterStartupPrompt = true
            }
        }
        .confirmationDialog("Run cluster startup actions?", isPresented: $showClusterStartupPrompt, titleVisibility: .visible) {
            Button("Run") { runClusterStartupActions() }
            Button("Skip", role: .cancel) {}
        } message: {
            Text("Run \(clusterStartupActions.count) remote startup action\(clusterStartupActions.count == 1 ? "" : "s") across this cluster.")
        }
    }

    private var finishedCount: Int {
        available.filter { managed in
            switch sessionManager.status(for: managed.id) {
            case .ready, .failed(_):
                return true
            case .waiting, .connecting, .disconnected:
                return false
            }
        }.count
    }

    @ViewBuilder private func terminal(_ id: String) -> some View {
        if let managed = TerminalSessionManager.shared.session(for: id) {
            if replicateInput {
                TerminalScreen(
                    sessionID: id,
                    session: managed.session,
                    aiConfiguration: managed.aiConfiguration,
                    connection: managed.connection,
                    settings: settings,
                    showsBackButton: false,
                    onExit: { dismiss() },
                    inputWriter: broadcastInput,
                    onRunRemoteAction: runClusterAction,
                    closeWithoutPrompt: false,
                    managesStartupActions: false,
                    onBackground: { dismiss() },
                    onClose: closeCluster,
                    isCluster: true
                )
            } else {
                TerminalScreen(
                    sessionID: id,
                    session: managed.session,
                    aiConfiguration: managed.aiConfiguration,
                    connection: managed.connection,
                    settings: settings,
                    showsBackButton: false,
                    onExit: { selectRemaining(after: id) }
                )
            }
        } else {
            Color.black
        }
    }

    private func broadcastInput(_ bytes: [UInt8]) {
        available.forEach { $0.session.write(bytes) }
    }

    private func runClusterAction(_ action: [String: Any]) {
        let name = action.string("name")
        // Each connection fills in its own {host}, {user_host}... variables.
        for managed in available {
            guard let commands = settings.resolveActionCommands(SSHActionCommand.parse(action["commands"]), for: managed.connection) else { continue }
            managed.session.runAction(name: name, commands: commands)
        }
    }

    private var clusterStartupActions: [(any ManagedTerminalIO, SSHStartupAction)] {
        available.flatMap { managed in
            guard let connection = managed.connection else { return [(any ManagedTerminalIO, SSHStartupAction)]() }
            return settings.startupActionPlan(for: connection).remote.map { (managed.session, $0) }
        }
    }

    private func runClusterStartupActions() {
        clusterStartupActions.forEach { session, action in
            session.runAction(name: action.name, commands: action.commands)
        }
    }

    private func closeCluster() {
        available.forEach { sessionManager.close($0.id) }
        dismiss()
    }

    private func selectRemaining(after removedID: String) {
        let remaining = available.filter { $0.id != removedID }
        guard let first = remaining.first else { dismiss(); return }
        if primaryID == removedID { primaryID = first.id }
        if secondaryID == removedID { secondaryID = remaining.first { $0.id != primaryID }?.id }
    }
}

private struct ClusterOpeningView: View {
    let sessions: [ManagedTerminalSession]
    let status: (String) -> ManagedTerminalStatus
    let open: (String) -> Void
    let background: () -> Void
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Opening cluster").font(.title2.weight(.semibold))
                Text("Terminals are being established. Open a ready session when you want to start working.")
                    .foregroundStyle(KaiTermPalette.secondaryText)
                ForEach(sessions) { session in
                    ClusterOpeningRow(session: session, status: status(session.id), open: { open(session.id) })
                }
                HStack(spacing: 10) {
                    Button("Background", action: background).buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                    Button("Close cluster", role: .destructive, action: close).buttonStyle(.bordered).frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
        .background(KaiTermPalette.background)
    }
}

private struct ClusterOpeningRow: View {
    let session: ManagedTerminalSession
    let status: ManagedTerminalStatus
    let open: () -> Void

    private var title: String {
        switch status {
        case .waiting: "Waiting"
        case .connecting: "Connecting"
        case .ready: "Ready"
        case .disconnected: "Disconnected"
        case .failed(_): "Failed"
        }
    }

    private var subtitle: String {
        if case .failed(let message) = status { return message }
        return session.subtitle
    }

    private var color: Color {
        switch status {
        case .ready: KaiTermPalette.success
        case .failed(_): .red
        default: KaiTermPalette.accent
        }
    }

    var body: some View {
        KaiTermCard {
            HStack(spacing: 12) {
                if case .waiting = status {
                    ProgressView().controlSize(.small)
                } else if case .connecting = status {
                    ProgressView().controlSize(.small)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.opacity(0.2)).frame(width: 22, height: 22)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.name).fontWeight(.medium)
                    Text(subtitle).font(.caption).foregroundStyle(KaiTermPalette.secondaryText).lineLimit(2)
                }
                Spacer()
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(color)
                if case .ready = status {
                    Button("Open", action: open)
                }
            }
            .padding(12)
        }
    }
}

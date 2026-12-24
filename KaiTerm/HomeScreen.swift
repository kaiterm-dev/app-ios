import SwiftUI
import KaiTermShared

struct HomeScreen: View {
    @ObservedObject var connection: ConnectionController
    @ObservedObject var sync: SyncViewModel
    @ObservedObject var settings: SettingsViewModel
    @ObservedObject private var sessionManager = TerminalSessionManager.shared
    @Environment(\.kaiTermAccent) private var accent
    @State private var showingAccount = false
    @State private var openSessionID: String?
    @State private var openClusterSessionIDs = [String]()
    @State private var openClusterPrefersSplit = false
    @State private var editingConnection: [String: Any]?
    @State private var editingCluster: [String: Any]?
    @State private var deleteConnection: [String: Any]?
    @State private var connectionError = ""
    @StateObject private var transfer = FileTransferController()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Quick start")
                        .font(.headline)
                    Text("Create entries when you need them. Open saved hosts from recent connections or Fleetbook.")
                        .font(.subheadline)
                        .foregroundStyle(KaiTermPalette.secondaryText)
                }
                .padding(.bottom, 4)

                if !openTerminalEntries.isEmpty {
                    sectionTitle("Open terminals")
                    KaiTermCard(tint: accent.opacity(0.42)) {
                        VStack(spacing: 0) {
                            ForEach(Array(openTerminalEntries.enumerated()), id: \.element.id) { index, managed in
                                if index > 0 { Divider().padding(.leading, 46) }
                                Button {
                                    if let clusterUUID = managed.clusterUUID {
                                        let clusterSessions = sessionManager.sessions(clusterUUID: clusterUUID)
                                        openClusterSessionIDs = clusterSessions.map(\.id)
                                        openClusterPrefersSplit = managed.clusterPrefersSplit
                                    } else { openSessionID = managed.id }
                                } label: {
                                    let typeColor = openTerminalTypeColor(managed.connection)
                                    let rawType = managed.connection?.string("type") ?? ""
                                    HStack(spacing: 12) {
                                        Image(systemName: ["sftp", "ftp"].contains(rawType) ? "folder.fill" : "terminal.fill")
                                            .foregroundStyle(typeColor)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(managed.clusterName?.isEmpty == false ? managed.clusterName! : managed.name)
                                                .foregroundStyle(.primary)
                                            if settings.bool("show_connection_host", true), let host = managed.connection?.string("host"), !host.isEmpty {
                                                Text(shortHost(host))
                                                    .font(.caption)
                                                    .foregroundStyle(KaiTermPalette.secondaryText)
                                            }
                                        }
                                        Spacer()
                                        if settings.bool("show_connection_type", true) {
                                            Text(rawType.isEmpty ? "SSH" : rawType.uppercased())
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(typeColor)
                                        }
                                    }
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        sessionManager.close(managed.id)
                                    } label: {
                                        Label("Close connection", systemImage: "xmark.circle")
                                    }
                                }
                            }
                        }
                    }
                }

                let recentConnections = settings.recentConnections()
                if !recentConnections.isEmpty {
                    sectionTitle("Recent")
                        .padding(.top, 4)
                    KaiTermCard {
                        VStack(spacing: 0) {
                            ForEach(Array(recentConnections.enumerated()), id: \.element.workspaceID) { index, item in
                                if index > 0 { Divider().padding(.leading, 46) }
                                RecentConnectionRow(
                                    connection: item,
                                    showType: settings.bool("show_connection_type", true),
                                    showHost: settings.bool("show_connection_host", true),
                                    typeColor: recentTypeColor(item),
                                    onOpen: { item.string("_recent_kind") == "cluster" ? openCluster(item) : open(item) },
                                    aiConfigurations: mobileAIConfigurations,
                                    onOpenWithAI: { open(item, aiConfiguration: $0) },
                                    onEdit: { if item.string("_recent_kind") == "cluster" { editingCluster = item } else { editingConnection = item } },
                                    onClone: { if item.string("_recent_kind") == "cluster" { editingCluster = cloned(item) } else { editingConnection = cloned(item) } },
                                    onDelete: { deleteConnection = item }
                                )
                            }
                        }
                    }
                }

                sectionTitle("Workspace")
                    .padding(.top, 4)

                NavigationLink {
                    FleetbookScreen(connection: connection, settings: settings)
                } label: {
                    FleetbookCard(connectionCount: settings.connections.count, clusterCount: settings.clusters.count)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.fleetbook")

                HStack(spacing: 10) {
                    NavigationLink {
                        ConnectionFormScreen(connection: connection, settings: settings)
                    } label: {
                        CompactActionCard(title: "New connection", icon: "plus", accent: accent)
                    }
                    .accessibilityIdentifier("home.newConnection")
                    NavigationLink {
                        ClusterFormScreen(settings: settings)
                    } label: {
                        CompactActionCard(title: "New cluster", icon: "person.3.fill", accent: KaiTermPalette.cluster)
                    }
                    .accessibilityIdentifier("home.newCluster")
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    NavigationLink {
                        RunbooksScreen(settings: settings)
                    } label: {
                        HomeFooterButton(title: "Runbooks", status: "Run", icon: "checklist", accent: accent)
                    }
                    .accessibilityIdentifier("home.runbooks")
                    NavigationLink {
                        SettingsScreen(sync: sync)
                    } label: {
                        HomeFooterButton(title: "Settings", status: "Configure", icon: "gearshape.fill", accent: accent)
                    }
                    .accessibilityIdentifier("home.settings")
                    Button {
                        if !sync.homeOpensAccount {
                            if !sync.state.busy { sync.syncNow() }
                        } else {
                            showingAccount = true
                        }
                    } label: {
                        HomeFooterButton(title: "Sync now", status: sync.homeStatus, icon: "arrow.triangle.2.circlepath", accent: sync.homeAccent)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(16)
        }
        .background(KaiTermPalette.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(get: { transfer.active }, set: { if !$0 { transfer.close() } })) {
            FileTransferScreen(controller: transfer) { transfer.close() }
        }
        .toolbarBackground(KaiTermPalette.surface, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 10) {
                    KaiTermMark()
                    VStack(alignment: .leading, spacing: 0) {
                        Text("KaiTerm")
                            .font(.headline.weight(.semibold))
                        Text("Mobile workspace")
                            .font(.caption2)
                            .foregroundStyle(KaiTermPalette.secondaryText)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    LocalTerminalScreen(settings: settings)
                } label: {
                    Image(systemName: "terminal.fill")
                        .foregroundStyle(accent)
                }
                .accessibilityLabel("Open local terminal")
            }
        }
        .navigationDestination(isPresented: $showingAccount) {
            SyncScreen(viewModel: sync)
        }
        .navigationDestination(isPresented: Binding(get: { openSessionID != nil }, set: { if !$0 { openSessionID = nil } })) {
            if let openSessionID {
                TerminalWorkspaceScreen(sessionIDs: [openSessionID], preferSplit: false, settings: settings)
            }
        }
        .navigationDestination(isPresented: Binding(get: { !openClusterSessionIDs.isEmpty }, set: { if !$0 { openClusterSessionIDs = [] } })) {
            TerminalWorkspaceScreen(sessionIDs: openClusterSessionIDs, preferSplit: openClusterPrefersSplit, replicateInput: true, settings: settings)
        }
        .navigationDestination(isPresented: Binding(get: { editingConnection != nil }, set: { if !$0 { editingConnection = nil } })) {
            if let editingConnection {
                ConnectionFormScreen(connection: connection, settings: settings, existing: editingConnection)
            }
        }
        .navigationDestination(isPresented: Binding(get: { editingCluster != nil }, set: { if !$0 { editingCluster = nil } })) {
            if let editingCluster { ClusterFormScreen(settings: settings, existing: editingCluster) }
        }
        .alert("Delete connection?", isPresented: Binding(get: { deleteConnection != nil }, set: { if !$0 { deleteConnection = nil } })) {
            Button("Delete", role: .destructive) {
                if let deleteConnection {
                    if deleteConnection.string("_recent_kind") == "cluster" { settings.deleteCluster(deleteConnection.string("uuid")) }
                    else { settings.deleteConnection(deleteConnection.string("uuid")) }
                }
                deleteConnection = nil
            }
            Button("Cancel", role: .cancel) { deleteConnection = nil }
        } message: {
            Text("This removes the connection from local settings and from the next uploaded settings document.")
        }
        .alert("Connection failed", isPresented: Binding(get: { !connectionError.isEmpty }, set: { if !$0 { connectionError = "" } })) {
            Button("OK", role: .cancel) { connectionError = "" }
        } message: {
            Text(connectionError)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .fontWeight(.semibold)
    }

    private var mobileAIConfigurations: [[String: Any]] {
        settings.objects("ai_configurations").filter {
            ["openai", "xai", "gemini", "nvidia", "groq", "cloudflare"].contains($0.string("provider").isEmpty ? "openai" : $0.string("provider"))
        }
    }

    private var openTerminalEntries: [ManagedTerminalSession] {
        var seenClusters = Set<String>()
        return sessionManager.sessions.filter { managed in
            guard let clusterUUID = managed.clusterUUID else { return true }
            return seenClusters.insert(clusterUUID).inserted
        }
    }

    private func openCluster(_ cluster: [String: Any]) {
        let targets = settings.clusterMembers(cluster).filter { ["", "ssh", "mysql"].contains($0.string("type")) }
        guard !targets.isEmpty else { connectionError = "This cluster has no available terminal connections."; return }
        openClusterPrefersSplit = cluster.string("open_mode") != "tabs"
        let sessions: [any ManagedTerminalIO] = targets.compactMap { item in
            guard item.string("type") == "mysql" else { return SSHSession() }
            guard let configuration = try? settings.resolveDatabase(item) else { return nil }
            return DatabaseSession(configuration: configuration, verifyHostKey: configuration.sshConfiguration.map(connection.hostKeyVerifier))
        }
        guard sessions.count == targets.count else { connectionError = "One or more cluster connections are invalid."; return }
        openClusterSessionIDs = zip(targets, sessions).map { item, session in
            sessionManager.register(
                session: session,
                name: item.string("name").isEmpty ? item.string("host") : item.string("name"),
                subtitle: sshEndpointSubtitle(item),
                connection: item,
                aiConfiguration: nil,
                settings: settings,
                clusterUUID: cluster.string("uuid"),
                clusterName: cluster.string("name"),
                clusterPrefersSplit: openClusterPrefersSplit,
                status: .waiting
            )
        }
        openClusterConnections(targets, cluster: cluster, ids: openClusterSessionIDs, index: 0)
    }

    // Pause between one cluster connection and the next (the "Connections and commands stagger").
    private func openNextClusterConnection(_ targets: [[String: Any]], cluster: [String: Any], ids: [String], index: Int) {
        let stagger = settings.staggerSeconds
        guard stagger > 0, index < targets.count else {
            openClusterConnections(targets, cluster: cluster, ids: ids, index: index)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + stagger) {
            openClusterConnections(targets, cluster: cluster, ids: ids, index: index)
        }
    }

    private func openClusterConnections(_ targets: [[String: Any]], cluster: [String: Any], ids: [String], index: Int) {
        guard index < targets.count else { settings.markClusterUsed(cluster.string("uuid")); return }
        let item = targets[index], id = ids[index]
        guard let managed = sessionManager.session(for: id) else {
            openNextClusterConnection(targets, cluster: cluster, ids: ids, index: index + 1)
            return
        }
        do {
            sessionManager.mark(id, .connecting)
            if let databaseSession = managed.session as? DatabaseSession {
                databaseSession.connect { result in
                    switch result { case .success: sessionManager.mark(id, .ready); case .failure(let error): sessionManager.mark(id, .failed(databaseErrorDescription(error))) }
                    openNextClusterConnection(targets, cluster: cluster, ids: ids, index: index + 1)
                }
                return
            }
            guard let sshSession = managed.session as? SSHSession else { throw SyncError.message("Unsupported terminal session.") }
            let configuration = try settings.resolveSSH(item)
            let checksum = unsupportedOptionsChecksum(configuration.warningConfiguration)
            connection.connect(session: sshSession, configuration: configuration, alreadyAcknowledged: settings.hasAcknowledgedOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum), remember: { settings.acknowledgeOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum) }) { result in
                switch result {
                case .success: sessionManager.mark(id, .ready)
                case .failure(let error): sessionManager.mark(id, .failed(error.localizedDescription))
                }
                openNextClusterConnection(targets, cluster: cluster, ids: ids, index: index + 1)
            }
        } catch {
            sessionManager.mark(id, .failed(error.localizedDescription))
            openNextClusterConnection(targets, cluster: cluster, ids: ids, index: index + 1)
        }
    }

    private func open(_ item: [String: Any], aiConfiguration: [String: Any]? = nil) {
        do {
            switch item.string("type") {
            case "sftp", "ftp":
                try transfer.open(item, settings: settings, connection: connection)
            case "mysql":
                let configuration = try settings.resolveDatabase(item)
                let session = DatabaseSession(configuration: configuration, verifyHostKey: configuration.sshConfiguration.map(connection.hostKeyVerifier))
                session.connect { result in
                    switch result {
                    case .success:
                        settings.markConnectionUsed(item.string("uuid"))
                        openSessionID = sessionManager.register(session: session,
                            name: item.string("name").isEmpty ? item.string("host") : item.string("name"),
                            subtitle: "\(item.string("host")):\(item["port"] as? Int ?? 3306)", connection: item, aiConfiguration: nil, settings: settings)
                    case .failure(let error): connectionError = databaseErrorDescription(error)
                    }
                }
            default:
                let configuration = try settings.resolveSSH(item)
                let checksum = unsupportedOptionsChecksum(configuration.warningConfiguration)
                connection.connect(
                    configuration: configuration,
                    alreadyAcknowledged: settings.hasAcknowledgedOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum),
                    remember: { settings.acknowledgeOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum) }
                ) { session in
                    settings.markConnectionUsed(item.string("uuid"))
                    openSessionID = sessionManager.register(
                        session: session,
                        name: item.string("name").isEmpty ? item.string("host") : item.string("name"),
                        subtitle: sshEndpointSubtitle(item),
                        connection: item,
                        aiConfiguration: aiConfiguration,
                        settings: settings
                    )
                }
            }
        } catch {
            connectionError = error.localizedDescription
        }
    }

    private func cloned(_ item: [String: Any]) -> [String: Any] {
        var copy = item
        copy["uuid"] = UUID().uuidString
        copy["name"] = "\(item.string("name").isEmpty ? "Connection" : item.string("name")) Copy"
        return copy
    }

    private func recentTypeColor(_ connection: [String: Any]) -> Color {
        let type = connection.string("_recent_kind") == "cluster" ? "cluster" : (connection.string("type").isEmpty ? "ssh" : connection.string("type"))
        guard settings.bool("tree_colors_enabled", true) else { return accent }
        let value = settings.text("tree_color_\(type)")
        return value.isEmpty ? accent : Color(recentFleetHex: value)
    }

    private func openTerminalTypeColor(_ connectionData: [String: Any]?) -> Color {
        let rawType = connectionData?.string("type") ?? ""
        let type = rawType.isEmpty ? "ssh" : rawType
        guard settings.bool("tree_colors_enabled", true) else { return accent }
        let value = settings.text("tree_color_\(type)")
        return value.isEmpty ? accent : Color(recentFleetHex: value)
    }
}

private struct RecentConnectionRow: View {
    let connection: [String: Any]
    let showType: Bool
    let showHost: Bool
    let typeColor: Color
    let onOpen: () -> Void
    let aiConfigurations: [[String: Any]]
    let onOpenWithAI: ([String: Any]) -> Void
    let onEdit: () -> Void
    let onClone: () -> Void
    let onDelete: () -> Void
    @State private var choosingAI = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: connection.string("_recent_kind") == "cluster" ? "person.3.fill" : (["sftp", "ftp"].contains(connection.string("type")) ? "folder.fill" : "terminal.fill"))
                    .foregroundStyle(typeColor)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(connection.string("name").isEmpty ? connection.string("host") : connection.string("name"))
                        .foregroundStyle(.primary)
                    if showHost && !connection.string("host").isEmpty {
                        Text(shortHost(connection.string("host")))
                            .font(.caption)
                            .foregroundStyle(KaiTermPalette.secondaryText)
                    }
                }
                Spacer()
                if showType {
                    Text(connection.string("_recent_kind") == "cluster" ? "CLUSTER" : (connection.string("type").isEmpty ? "SSH" : connection.string("type").uppercased()))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(typeColor)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { choosingAI = true } label: { Label("Open with AI", systemImage: "sparkles") }
                .disabled(connection.string("_recent_kind") == "cluster" || !["", "ssh"].contains(connection.string("type")) || aiConfigurations.isEmpty)
            Button(action: onEdit) { Label("Edit", systemImage: "pencil") }
            Button(action: onClone) { Label("Clone", systemImage: "doc.on.doc") }
            Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
        }
        .confirmationDialog("Open with AI", isPresented: $choosingAI, titleVisibility: .visible) {
            ForEach(aiConfigurations, id: \.workspaceID) { configuration in
                Button(configuration.string("name").isEmpty ? "AI" : configuration.string("name")) {
                    onOpenWithAI(configuration)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

}

private extension Color {
    init(recentFleetHex: String) {
        let clean = recentFleetHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let value = UInt64(clean, radix: 16) ?? 0xffffff
        self.init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

func shortHost(_ host: String) -> String {
    WorkspaceBridgeFactory.shared.displayHostName(host: host) + (host.split(separator: ",").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count > 1 ? " +" : "")
}

private struct CompactActionCard: View {
    let title: String
    let icon: String
    let accent: Color

    var body: some View {
        KaiTermCard {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 36, height: 36)
                    .background(accent.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

private struct FleetbookCard: View {
    let connectionCount: Int
    let clusterCount: Int
    @Environment(\.kaiTermAccent) private var accent

    var body: some View {
        KaiTermCard(tint: accent, emphasized: true) {
            HStack(spacing: 14) {
                Image(systemName: "book.closed.fill")
                    .font(.title3)
                    .foregroundStyle(accent)
                    .frame(width: 46, height: 46)
                    .background(accent.opacity(0.22))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Fleetbook")
                        .font(.headline.weight(.semibold))
                    Text("\(connectionCount) \(connectionCount == 1 ? "connection" : "connections") · \(clusterCount) \(clusterCount == 1 ? "cluster" : "clusters")")
                        .font(.caption)
                        .foregroundStyle(KaiTermPalette.secondaryText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(KaiTermPalette.secondaryText)
            }
            .padding(18)
        }
    }
}

private struct HomeFooterButton: View {
    let title: String
    let status: String
    let icon: String
    let accent: Color
    @ScaledMetric(relativeTo: .body) private var iconSize = 18

    var body: some View {
        KaiTermCard {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(accent)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
    }
}

private extension SyncViewModel {
    var homeConfigured: Bool { state.signedIn && state.hasStoredPassphrase }
    var homeOpensAccount: Bool { state.isError || !homeConfigured }
    var homeStatus: String {
        if state.busy { return "Syncing…" }
        if state.isError { return "Error" }
        if !state.signedIn { return "Sign in" }
        if !state.hasStoredPassphrase { return "Set up" }
        return "Up to date"
    }
    var homeAccent: Color {
        if state.isError { return .red }
        if state.signedIn && state.hasStoredPassphrase { return KaiTermPalette.success }
        return KaiTermPalette.secondaryText
    }
}

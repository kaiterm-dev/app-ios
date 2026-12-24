import SwiftUI
import KaiTermShared

private enum FleetRow {
    case folder(path: String, depth: Int)
    case connection(value: [String: Any], depth: Int)
}

struct FleetbookScreen: View {
    @ObservedObject var connection: ConnectionController
    @ObservedObject var settings: SettingsViewModel
    @State private var query = ""
    @State private var expandedFolders = Set<String>()
    @State private var notice = ""
    @StateObject private var transfer = FileTransferController()
    @State private var activeSessionID: String?
    @State private var clusterSessionIDs = [String]()
    @State private var clusterPrefersSplit = false
    @State private var editingConnection: [String: Any]?
    @State private var editingCluster: [String: Any]?
    @State private var deleteTarget: (uuid: String, isCluster: Bool)?
    @Environment(\.kaiTermAccent) private var accent

    var body: some View {
        List {
            if settings.connections.isEmpty && settings.clusters.isEmpty {
                ContentUnavailableView {
                    Label("Your Fleetbook is empty", systemImage: "book.closed.fill")
                } description: {
                    Text("Create a connection or download your synced workspace.")
                } actions: {
                    NavigationLink("Add connection") { ConnectionFormScreen(connection: connection, settings: settings) }
                    NavigationLink("Add cluster") { ClusterFormScreen(settings: settings) }
                }
                .listRowBackground(Color.clear)
            }

            if !fleetRows.isEmpty {
                Section("Connections") {
                    ForEach(Array(fleetRows.enumerated()), id: \.offset) { _, row in
                        switch row {
                        case let .folder(path, depth):
                            Button {
                                if expandedFolders.contains(path) { expandedFolders.remove(path) } else { expandedFolders.insert(path) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: query.isEmpty && !expandedFolders.contains(path) ? "chevron.right" : "chevron.down")
                                        .foregroundStyle(KaiTermPalette.secondaryText)
                                    Image(systemName: "folder.fill").foregroundStyle(fleetColor("tree_color_folder", fallback: accent))
                                    let lastComponent: String = path.split(separator: "/").last.map(String.init) ?? path
                                    Text(lastComponent).foregroundStyle(.primary)
                                }
                                .padding(.leading, CGFloat(depth * 12))
                            }
                            .buttonStyle(.plain)
                        case let .connection(item, depth):
                            ConnectionFleetRow(item: item, depth: depth, typeColor: fleetColor("tree_color_\(item.string("type").isEmpty ? "ssh" : item.string("type"))", fallback: accent), showType: settings.bool("show_connection_type", true), showHost: settings.bool("show_connection_host", true), connection: connection, settings: settings, transfer: transfer, notice: $notice, activeSessionID: $activeSessionID,
                                onEdit: { editingConnection = item }, onClone: { editingConnection = cloned(item, fallbackName: "Connection") }, onDelete: { deleteTarget = (item.string("uuid"), false) })
                        }
                    }
                }
            }

            if !filteredClusters.isEmpty {
                Section("Clusters") {
                    ForEach(filteredClusters, id: \.workspaceID) { cluster in
                        Button { openCluster(cluster) } label: { Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cluster.string("name").isEmpty ? "Unnamed cluster" : cluster.string("name"))
                                Text(clusterSummary(cluster))
                                    .font(.caption)
                                    .foregroundStyle(KaiTermPalette.secondaryText)
                            }
                        } icon: {
                            Image(systemName: "person.3.fill").foregroundStyle(fleetColor("tree_color_cluster", fallback: KaiTermPalette.cluster))
                        } }.buttonStyle(.plain)
                        .contextMenu {
                            Button { editingCluster = cluster } label: { Label("Edit", systemImage: "pencil") }
                            Button { editingCluster = cloned(cluster, fallbackName: "Cluster") } label: { Label("Clone", systemImage: "doc.on.doc") }
                            Button(role: .destructive) { deleteTarget = (cluster.string("uuid"), true) } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                }
            }

            if !query.isEmpty && fleetRows.isEmpty && filteredClusters.isEmpty {
                ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
            }
        }
        .searchable(text: $query, prompt: "Search connections and clusters")
        .scrollContentBackground(.hidden)
        .background(KaiTermPalette.background)
        .navigationTitle("Fleetbook")
        .navigationDestination(isPresented: Binding(get: { activeSessionID != nil }, set: { if !$0 { activeSessionID = nil } })) {
            if let activeSessionID {
                TerminalWorkspaceScreen(sessionIDs: [activeSessionID], preferSplit: false, replicateInput: false, settings: settings)
            }
        }
        .navigationDestination(isPresented: Binding(get: { !clusterSessionIDs.isEmpty }, set: { if !$0 { clusterSessionIDs = [] } })) {
            TerminalWorkspaceScreen(sessionIDs: clusterSessionIDs, preferSplit: clusterPrefersSplit, replicateInput: true, settings: settings)
        }
        .navigationDestination(isPresented: Binding(get: { transfer.active }, set: { if !$0 { transfer.close() } })) {
            FileTransferScreen(controller: transfer) { transfer.close() }
        }
        .navigationDestination(isPresented: Binding(get: { editingConnection != nil }, set: { if !$0 { editingConnection = nil } })) {
            if let editingConnection { ConnectionFormScreen(connection: connection, settings: settings, existing: editingConnection) }
        }
        .navigationDestination(isPresented: Binding(get: { editingCluster != nil }, set: { if !$0 { editingCluster = nil } })) {
            if let editingCluster { ClusterFormScreen(settings: settings, existing: editingCluster) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                NavigationLink { ClusterFormScreen(settings: settings) } label: { Label("Cluster", systemImage: "person.3.fill") }
                    .accessibilityIdentifier("fleetbook.addCluster")
                Spacer()
                NavigationLink { ConnectionFormScreen(connection: connection, settings: settings) } label: { Label("Connection", systemImage: "plus") }
                    .accessibilityIdentifier("fleetbook.addConnection")
            }
        }
        .alert("Could not open connection", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("OK", role: .cancel) { notice = "" }
        } message: { Text(notice) }
        .confirmationDialog(deleteTarget?.isCluster == true ? "Delete cluster?" : "Delete connection?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let target = deleteTarget else { return }
                if target.isCluster { settings.deleteCluster(target.uuid) } else { settings.deleteConnection(target.uuid) }
                deleteTarget = nil
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("This removes the item from local settings and from the next uploaded settings document.")
        }
    }

    private var filteredConnections: [[String: Any]] { settings.connections.filter { settings.connectionMatches($0, query.trimmingCharacters(in: .whitespacesAndNewlines)) }.sorted(by: workspaceSort) }
    private var filteredClusters: [[String: Any]] { settings.clusters.filter { settings.clusterMatches($0, query.trimmingCharacters(in: .whitespacesAndNewlines)) }.sorted(by: workspaceSort) }
    private var fleetRows: [FleetRow] {
        var rows = [FleetRow]()
        let folders = Set(filteredConnections.flatMap { item -> [String] in
            let parts = normalizeFolder(item.string("folder")).split(separator: "/").map(String.init)
            return parts.indices.map { parts.prefix($0 + 1).joined(separator: "/") }
        })
        func append(parent: String, depth: Int) {
            filteredConnections.filter { normalizeFolder($0.string("folder")) == parent }.sorted(by: workspaceSort).forEach {
                rows.append(.connection(value: $0, depth: depth))
            }
            folders.filter { folderParent($0) == parent }.sorted().forEach { folder in
                rows.append(.folder(path: folder, depth: depth))
                if !query.isEmpty || expandedFolders.contains(folder) { append(parent: folder, depth: depth + 1) }
            }
        }
        append(parent: "", depth: 0)
        return rows
    }
    private func workspaceSort(_ lhs: [String: Any], _ rhs: [String: Any]) -> Bool {
        lhs.string("name").localizedCaseInsensitiveCompare(rhs.string("name")) == .orderedAscending
    }

    private func folderParent(_ path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    private func fleetColor(_ key: String, fallback: Color) -> Color {
        guard settings.bool("tree_colors_enabled", true) else { return fallback }
        let value = settings.text(key)
        return value.isEmpty ? fallback : Color(fleetHex: value)
    }

    private func clusterSummary(_ cluster: [String: Any]) -> String {
        let count = (cluster["connection_uuids"] as? [String] ?? []).count + (cluster["folder_paths"] as? [String] ?? []).count
        return "\(count) target\(count == 1 ? "" : "s") · \(cluster.string("open_mode") == "tabs" ? "Separate tabs" : "Split tab")"
    }

    private func openCluster(_ cluster: [String: Any]) {
        let targets = settings.clusterMembers(cluster).filter { ["", "ssh", "mysql"].contains($0.string("type")) }
        guard !targets.isEmpty else { notice = "This cluster has no available terminal connections."; return }
        clusterPrefersSplit = cluster.string("open_mode") != "tabs"
        let sessions: [any ManagedTerminalIO] = targets.compactMap { item in
            guard item.string("type") == "mysql" else { return SSHSession() }
            guard let configuration = try? settings.resolveDatabase(item) else { return nil }
            return DatabaseSession(configuration: configuration, verifyHostKey: configuration.sshConfiguration.map(connection.hostKeyVerifier))
        }
        guard sessions.count == targets.count else { notice = "One or more cluster connections are invalid."; return }
        clusterSessionIDs = zip(targets, sessions).map { item, session in
            TerminalSessionManager.shared.register(
                session: session,
                name: item.string("name").isEmpty ? item.string("host") : item.string("name"),
                subtitle: sshEndpointSubtitle(item),
                connection: item,
                aiConfiguration: nil,
                settings: settings,
                clusterUUID: cluster.string("uuid"),
                clusterName: cluster.string("name"),
                clusterPrefersSplit: cluster.string("open_mode") != "tabs",
                status: .waiting
            )
        }
        openClusterConnections(targets, cluster: cluster, ids: clusterSessionIDs, index: 0)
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
        guard let managed = TerminalSessionManager.shared.session(for: id) else {
            openNextClusterConnection(targets, cluster: cluster, ids: ids, index: index + 1)
            return
        }
        do {
            TerminalSessionManager.shared.mark(id, .connecting)
            if let databaseSession = managed.session as? DatabaseSession {
                databaseSession.connect { result in
                    switch result { case .success: TerminalSessionManager.shared.mark(id, .ready); case .failure(let error): TerminalSessionManager.shared.mark(id, .failed(databaseErrorDescription(error))) }
                    openNextClusterConnection(targets, cluster: cluster, ids: ids, index: index + 1)
                }
                return
            }
            guard let sshSession = managed.session as? SSHSession else { throw SyncError.message("Unsupported terminal session.") }
            let configuration = try settings.resolveSSH(item)
            let checksum = unsupportedOptionsChecksum(configuration.warningConfiguration)
            connection.connect(
                session: sshSession,
                configuration: configuration,
                alreadyAcknowledged: settings.hasAcknowledgedOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum),
                remember: { settings.acknowledgeOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum) }
            ) { result in
                switch result {
                case .success: TerminalSessionManager.shared.mark(id, .ready)
                case .failure(let error): TerminalSessionManager.shared.mark(id, .failed(error.localizedDescription))
                }
                openNextClusterConnection(targets, cluster: cluster, ids: ids, index: index + 1)
            }
        } catch {
            TerminalSessionManager.shared.mark(id, .failed(error.localizedDescription))
            openNextClusterConnection(targets, cluster: cluster, ids: ids, index: index + 1)
        }
    }

    private func cloned(_ source: [String: Any], fallbackName: String) -> [String: Any] {
        var copy = source
        copy["uuid"] = UUID().uuidString
        copy["name"] = "\(source.string("name").isEmpty ? fallbackName : source.string("name")) Copy"
        return copy
    }
}

private extension Color {
    init(fleetHex: String) {
        let clean = fleetHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let value = UInt64(clean, radix: 16) ?? 0xffffff
        self.init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

private struct ConnectionFleetRow: View {
    let item: [String: Any]
    let depth: Int
    let typeColor: Color
    let showType: Bool
    let showHost: Bool
    @ObservedObject var connection: ConnectionController
    @ObservedObject var settings: SettingsViewModel
    @ObservedObject var transfer: FileTransferController
    @Binding var notice: String
    @Binding var activeSessionID: String?
    let onEdit: () -> Void
    let onClone: () -> Void
    let onDelete: () -> Void
    @State private var choosingAI = false

    var body: some View {
        Button(action: { open() }) {
            HStack(spacing: 12) {
                Image(systemName: ["sftp", "ftp"].contains(item.string("type")) ? "folder.fill" : "terminal.fill")
                    .foregroundStyle(typeColor)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.string("name").isEmpty ? item.string("host") : item.string("name"))
                        .foregroundStyle(.primary)
                    if showHost && !item.string("host").isEmpty {
                        Text(shortHost(item.string("host")))
                            .font(.caption)
                            .foregroundStyle(KaiTermPalette.secondaryText)
                    }
                }
                Spacer()
                if showType {
                    Text(item.string("type").isEmpty ? "SSH" : item.string("type").uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(typeColor)
                }
            }
            .padding(.leading, CGFloat(depth * 12))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { choosingAI = true } label: { Label("Open with AI", systemImage: "sparkles") }
                .disabled(item.string("type") != "ssh" || mobileAIConfigurations.isEmpty)
            Button(action: onEdit) { Label("Edit", systemImage: "pencil") }
            Button(action: onClone) { Label("Clone", systemImage: "doc.on.doc") }
            Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
        }
        .confirmationDialog("Open with AI", isPresented: $choosingAI, titleVisibility: .visible) {
            ForEach(mobileAIConfigurations, id: \.workspaceID) { configuration in
                Button("\(configuration.string("name").isEmpty ? "AI" : configuration.string("name")) · \(providerLabel(configuration.string("provider")))") {
                    open(aiConfiguration: configuration)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var mobileAIConfigurations: [[String: Any]] {
        settings.objects("ai_configurations").filter { ["openai", "xai", "gemini", "nvidia", "groq", "cloudflare"].contains($0.string("provider").isEmpty ? "openai" : $0.string("provider")) }
    }

    private func providerLabel(_ provider: String) -> String {
        switch provider { case "xai": "Grok"; case "gemini": "Gemini"; case "nvidia": "NVIDIA"; case "groq": "Groq"; case "cloudflare": "Cloudflare"; default: "OpenAI" }
    }

    private func open(aiConfiguration: [String: Any]? = nil) {
        do {
            switch item.string("type") {
            case "sftp", "ftp":
                try transfer.open(item, settings: settings, connection: connection)
            case "", "ssh":
                let configuration = try settings.resolveSSH(item)
                let checksum = unsupportedOptionsChecksum(configuration.warningConfiguration)
                connection.connect(
                    configuration: configuration,
                    alreadyAcknowledged: settings.hasAcknowledgedOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum),
                    remember: { settings.acknowledgeOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum) }
                ) { session in
                    settings.markConnectionUsed(item.string("uuid"))
                    activeSessionID = TerminalSessionManager.shared.register(
                        session: session,
                        name: item.string("name").isEmpty ? item.string("host") : item.string("name"),
                        subtitle: sshEndpointSubtitle(item),
                        connection: item,
                        aiConfiguration: aiConfiguration,
                        settings: settings
                    )
                }
            case "mysql":
                let configuration = try settings.resolveDatabase(item)
                let session = DatabaseSession(configuration: configuration, verifyHostKey: configuration.sshConfiguration.map(connection.hostKeyVerifier))
                session.connect { result in
                    switch result {
                    case .success:
                        settings.markConnectionUsed(item.string("uuid"))
                        activeSessionID = TerminalSessionManager.shared.register(session: session,
                            name: item.string("name").isEmpty ? item.string("host") : item.string("name"),
                            subtitle: "\(item.string("host")):\(item["port"] as? Int ?? 3306)", connection: item, aiConfiguration: nil, settings: settings)
                    case .failure(let error): notice = databaseErrorDescription(error)
                    }
                }
            default: notice = "Opening \(item.string("type").uppercased()) connections is not available on iOS yet."
            }
        } catch { notice = error.localizedDescription }
    }
}
